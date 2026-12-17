import copy
import json
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import MagicMock, Mock, patch
from urllib.error import URLError
import ssl
from urllib.request import Request

MODULE = runpy.run_path(str(Path(__file__).resolve().parents[1] / '.devcontainer/scripts/kafdino-network.py'))
G = MODULE['fetch_subscription'].__globals__


class DownloadTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        p = patch.dict(os.environ, KAFDINO_RUNTIME_STATE=self.temp.name)
        p.start()
        self.addCleanup(p.stop)

    def settings(self, machine='a', mode='local'):
        (self.root / 'subscription-machine.json').write_text(json.dumps({'machineId': 'a'}))
        (self.root / 'subscription-download.json').write_text(json.dumps({
            'schemaVersion': 1, 'mode': mode, 'endpoint': 'http://host.docker.internal:7897', 'machineId': machine}))

    def response(self):
        r = MagicMock()
        r.__enter__.return_value = r
        r.status = 200
        r.read.return_value = b'payload'
        return r

    def test_clean_install_defaults_to_auto(self):
        self.assertEqual(MODULE['download_settings']()['mode'], 'auto')

    def test_explicit_proxy_ignores_no_proxy(self):
        request = Request('https://example.invalid/subscription')
        with patch.dict(os.environ, no_proxy='*', NO_PROXY='*'):
            MODULE['DownloadProxyHandler']({}).proxy_open(request, 'http://host.docker.internal:7897', 'https')
        self.assertEqual(request.host, 'host.docker.internal:7897')
        self.assertEqual(request._tunnel_host, 'example.invalid')

    def test_auto_falls_back_to_direct(self):
        direct, internal = Mock(), Mock()
        direct.open.return_value = self.response()
        internal.open.side_effect = URLError(ssl.SSLError('EOF'))
        with patch.dict(G, build_opener=Mock(side_effect=[direct, internal])):
            self.assertEqual(MODULE['fetch_subscription']('https://example.invalid'), b'payload')
        self.assertEqual(direct.open.call_count, 1)

    def test_explicit_proxy_failure_never_falls_back_or_leaks_url(self):
        self.settings()
        direct, external = Mock(), Mock()
        external.open.side_effect = URLError('https://secret.invalid/?token=private')
        with patch.dict(G, build_opener=Mock(side_effect=[direct, external])):
            with self.assertRaises(MODULE['NetworkError']) as error:
                MODULE['fetch_subscription']('https://example.invalid')
        direct.open.assert_not_called()
        self.assertNotIn('private', str(error.exception))

    def test_moved_machine_requires_confirmation(self):
        self.settings(machine='old')
        self.assertTrue(MODULE['download_settings'](strict=False)['needsConfirmation'])
        with self.assertRaises(MODULE['NetworkError']):
            MODULE['download_settings']()

    def test_custom_proxy_default_http_port(self):
        self.settings(mode='custom')
        path = self.root / 'subscription-download.json'
        settings = json.loads(path.read_text())
        settings['endpoint'] = 'http://proxy.example'
        path.write_text(json.dumps(settings))
        self.assertEqual(MODULE['download_settings']()['endpoint'], 'http://proxy.example')

    def test_missing_machine_marker_requires_confirmation(self):
        self.settings()
        (self.root / 'subscription-machine.json').unlink()
        with self.assertRaises(MODULE['NetworkError']):
            MODULE['download_settings']()

    def test_corrupt_config_does_not_silently_use_auto(self):
        (self.root / 'subscription-download.json').write_text('{')
        with self.assertRaises(MODULE['NetworkError']):
            MODULE['download_settings']()

    def test_failed_update_preserves_nodes(self):
        state = {'nodes': [{'id': 'existing'}], 'subscriptions': [{'id': 's', 'url': 'https://example.invalid'}]}
        nodes = copy.deepcopy(state['nodes'])
        with patch.dict(G, fetch_subscription=Mock(side_effect=MODULE['NetworkError']('failed'))):
            with self.assertRaises(MODULE['NetworkError']):
                MODULE['update_subscriptions'](state)
        self.assertEqual(state['nodes'], nodes)

    def test_test_command_does_not_save_or_restart(self):
        state = {'subscriptions': [{'url': 'https://example.invalid'}]}
        original = copy.deepcopy(state)
        save, restart = Mock(), Mock()
        with patch.dict(G, fetch_subscription=Mock(return_value=b'data'), extract_links=Mock(return_value=['link']), save_state=save, start_xray=restart):
            self.assertIn('1', MODULE['test_subscription_download'](state)['message'])
        self.assertEqual(state, original)
        save.assert_not_called()
        restart.assert_not_called()

    def test_client_profile_changes_request_header(self):
        self.settings()
        direct, external = Mock(), Mock()
        external.open.return_value = self.response()
        with patch.dict(G, build_opener=Mock(side_effect=[direct, external])):
            MODULE['fetch_subscription']('https://example.invalid', 'v2rayn')
        self.assertEqual(external.open.call_args.args[0].get_header('User-agent'), 'v2rayN')

    def test_add_and_readd_preserve_profile(self):
        state = {'nodes': [], 'subscriptions': []}
        fetch = Mock(return_value=b'data')
        with patch.dict(G, fetch_subscription=fetch, extract_links=Mock(return_value=['link']), import_links=Mock(return_value={'accepted': 1})):
            MODULE['add_subscription'](state, 'https://example.invalid', 'sample', 'v2rayn')
            MODULE['add_subscription'](state, 'https://example.invalid', 'sample')
        self.assertEqual(state['subscriptions'][0]['clientProfile'], 'v2rayn')
        self.assertEqual(fetch.call_args.args[1], 'v2rayn')

    def test_update_all_respects_each_saved_profile_and_legacy_default(self):
        state = {'nodes': [], 'subscriptions': [
            {'id': 'one', 'url': 'https://one.invalid', 'clientProfile': 'v2rayn'},
            {'id': 'two', 'url': 'https://two.invalid'}]}
        fetch = Mock(return_value=b'data')
        with patch.dict(G, fetch_subscription=fetch, extract_links=Mock(return_value=['link']), import_links=Mock(return_value={'accepted': 1})):
            MODULE['update_subscriptions'](state)
        self.assertEqual([c.args[1] for c in fetch.call_args_list], ['v2rayn', 'default'])

    def test_failed_profile_change_preserves_previous_profile(self):
        state = {'nodes': [{'id': 'existing'}], 'subscriptions': [{'id': 'one', 'url': 'https://one.invalid', 'clientProfile': 'default'}]}
        with patch.dict(G, fetch_subscription=Mock(side_effect=MODULE['NetworkError']('403'))):
            with self.assertRaises(MODULE['NetworkError']):
                MODULE['update_subscriptions'](state, 'one', 'v2rayn')
        self.assertEqual(state['subscriptions'][0]['clientProfile'], 'default')
        self.assertEqual(state['nodes'], [{'id': 'existing'}])

    def test_bulk_profile_change_rejected(self):
        with self.assertRaises(MODULE['NetworkError']):
            MODULE['update_subscriptions']({'subscriptions': []}, client_profile='v2rayn')

    def test_selected_update_changes_only_selected_subscription(self):
        state = {'nodes': [], 'subscriptions': [
            {'id': 'one', 'url': 'https://one.invalid'},
            {'id': 'two', 'url': 'https://two.invalid'}]}
        untouched = copy.deepcopy(state['subscriptions'][1])
        fetch = Mock(return_value=b'data')
        with patch.dict(G, fetch_subscription=fetch, extract_links=Mock(return_value=['link']), import_links=Mock(return_value={'accepted': 1})):
            MODULE['update_subscriptions'](state, 'one', 'v2rayn')
        fetch.assert_called_once_with('https://one.invalid', 'v2rayn')
        self.assertEqual(state['subscriptions'][0]['clientProfile'], 'v2rayn')
        self.assertEqual(state['subscriptions'][1], untouched)

    def test_profile_survives_state_roundtrip(self):
        state = MODULE['default_state']()
        state['subscriptions'] = [{'id': 'sample', 'clientProfile': 'v2rayn'}]
        with patch.dict(os.environ, KAFDINO_NETWORK_HOME=self.temp.name):
            MODULE['save_state'](state)
            restored = MODULE['load_state']()
        self.assertEqual(restored['subscriptions'][0]['clientProfile'], 'v2rayn')


if __name__ == '__main__':
    unittest.main()
