using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Management;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace Kafdino.VsCodeWindowIcon
{
    internal static class Program
    {
        private const uint EventObjectCreate = 0x8000;
        private const uint EventObjectDestroy = 0x8001;
        private const uint EventObjectShow = 0x8002;
        private const uint EventObjectHide = 0x8003;
        private const uint WineventOutOfContext = 0x0000;
        private const uint WineventSkipOwnProcess = 0x0002;
        private const int ObjidWindow = 0;
        private const int ChildidSelf = 0;
        private const uint WmSetIcon = 0x0080;
        private const uint WmQuit = 0x0012;
        private const uint WmApplyIcon = 0x8001;
        private const int IconSmall = 0;
        private const int IconBig = 1;
        private const int IconSmall2 = 2;
        private const uint ImageIcon = 1;
        private const uint LrLoadFromFile = 0x0010;
        private const int SmCxIcon = 11;
        private const int SmCyIcon = 12;
        private const int SmCxSmallIcon = 49;
        private const int SmCySmallIcon = 50;
        private const uint GaRoot = 2;
        private const int GwlStyle = -16;
        private const long WsChild = 0x40000000L;

        private static readonly object Gate = new object();
        private static readonly HashSet<IntPtr> VisibleTargetWindows = new HashSet<IntPtr>();
        private static readonly HashSet<int> MatchingProcessIds = new HashSet<int>();
        private static readonly Dictionary<IntPtr, Timer> RetryTimers = new Dictionary<IntPtr, Timer>();
        private static readonly PropertyKey AppUserModelIdKey = new PropertyKey(
            new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),
            5
        );

        private static string userDataDirectory;
        private static string codeExecutable;
        private static string appUserModelId;
        private static IntPtr smallIcon;
        private static IntPtr largeIcon;
        private static uint messageThreadId;
        private static bool sawTargetWindow;
        private static Timer startupTimer;
        private static Timer exitTimer;
        private static WinEventDelegate winEventCallback;

        [STAThread]
        private static int Main(string[] args)
        {
            Dictionary<string, string> options = ParseArguments(args);
            string iconPath;
            if (!options.TryGetValue("icon", out iconPath) || String.IsNullOrWhiteSpace(iconPath))
            {
                return 2;
            }

            smallIcon = LoadImage(
                IntPtr.Zero,
                iconPath,
                ImageIcon,
                GetSystemMetrics(SmCxSmallIcon),
                GetSystemMetrics(SmCySmallIcon),
                LrLoadFromFile
            );
            largeIcon = LoadImage(
                IntPtr.Zero,
                iconPath,
                ImageIcon,
                GetSystemMetrics(SmCxIcon),
                GetSystemMetrics(SmCyIcon),
                LrLoadFromFile
            );
            if (smallIcon == IntPtr.Zero || largeIcon == IntPtr.Zero)
            {
                ReleaseIcons();
                return 3;
            }

            if (options.ContainsKey("validate-only"))
            {
                ReleaseIcons();
                return 0;
            }

            if (!options.TryGetValue("user-data-dir", out userDataDirectory) ||
                !options.TryGetValue("code-exe", out codeExecutable) ||
                !options.TryGetValue("app-id", out appUserModelId) ||
                String.IsNullOrWhiteSpace(userDataDirectory) ||
                String.IsNullOrWhiteSpace(codeExecutable) ||
                String.IsNullOrWhiteSpace(appUserModelId))
            {
                ReleaseIcons();
                return 2;
            }

            userDataDirectory = NormalizePath(userDataDirectory);
            codeExecutable = NormalizePath(codeExecutable);
            int startupTimeoutMilliseconds = GetIntegerOption(options, "startup-timeout-ms", 120000, 5000, 600000);

            bool ownsMutex;
            using (Mutex instanceMutex = new Mutex(true, "Local\\" + appUserModelId + ".WindowIcon", out ownsMutex))
            {
                if (!ownsMutex)
                {
                    ReleaseIcons();
                    return 0;
                }

                try
                {
                    messageThreadId = GetCurrentThreadId();
                    NativeMessage ignored;
                    PeekMessage(out ignored, IntPtr.Zero, 0, 0, 0);

                    winEventCallback = HandleWinEvent;
                    IntPtr eventHook = SetWinEventHook(
                        EventObjectCreate,
                        EventObjectHide,
                        IntPtr.Zero,
                        winEventCallback,
                        0,
                        0,
                        WineventOutOfContext | WineventSkipOwnProcess
                    );
                    if (eventHook == IntPtr.Zero)
                    {
                        return 4;
                    }

                    try
                    {
                        EnumWindows(InspectExistingWindow, IntPtr.Zero);
                        startupTimer = new Timer(
                            delegate
                            {
                                lock (Gate)
                                {
                                    if (!sawTargetWindow)
                                    {
                                        RequestQuit();
                                    }
                                }
                            },
                            null,
                            startupTimeoutMilliseconds,
                            Timeout.Infinite
                        );

                        NativeMessage message;
                        while (GetMessage(out message, IntPtr.Zero, 0, 0) > 0)
                        {
                            if (message.Message == WmApplyIcon)
                            {
                                CompleteDelayedApply(message.WParam);
                            }
                            else
                            {
                                TranslateMessage(ref message);
                                DispatchMessage(ref message);
                            }
                        }
                    }
                    finally
                    {
                        UnhookWinEvent(eventHook);
                    }
                }
                finally
                {
                    DisposeTimers();
                    ReleaseIcons();
                    try
                    {
                        instanceMutex.ReleaseMutex();
                    }
                    catch (ApplicationException)
                    {
                    }
                }
            }

            return 0;
        }

        private static Dictionary<string, string> ParseArguments(string[] args)
        {
            Dictionary<string, string> options = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (int index = 0; index < args.Length; index++)
            {
                string argument = args[index];
                if (!argument.StartsWith("--", StringComparison.Ordinal))
                {
                    continue;
                }

                string name = argument.Substring(2);
                if (String.Equals(name, "validate-only", StringComparison.OrdinalIgnoreCase))
                {
                    options[name] = "true";
                    continue;
                }

                if (index + 1 < args.Length)
                {
                    options[name] = args[++index];
                }
            }
            return options;
        }

        private static int GetIntegerOption(
            IDictionary<string, string> options,
            string name,
            int defaultValue,
            int minimum,
            int maximum)
        {
            string rawValue;
            int value;
            if (!options.TryGetValue(name, out rawValue) || !Int32.TryParse(rawValue, out value))
            {
                return defaultValue;
            }
            return Math.Max(minimum, Math.Min(maximum, value));
        }

        private static string NormalizePath(string path)
        {
            return System.IO.Path.GetFullPath(path.Trim().Trim('"')).TrimEnd('\\');
        }

        private static bool InspectExistingWindow(IntPtr windowHandle, IntPtr parameter)
        {
            TryApplyToTargetWindow(windowHandle, true);
            return true;
        }

        private static void HandleWinEvent(
            IntPtr hook,
            uint eventType,
            IntPtr windowHandle,
            int objectId,
            int childId,
            uint eventThread,
            uint eventTime)
        {
            if (windowHandle == IntPtr.Zero || objectId != ObjidWindow || childId != ChildidSelf)
            {
                return;
            }

            if (eventType == EventObjectDestroy)
            {
                HandleDestroyedWindow(windowHandle);
                return;
            }

            if (eventType == EventObjectCreate || eventType == EventObjectShow)
            {
                TryApplyToTargetWindow(windowHandle, true);
            }
        }

        private static void TryApplyToTargetWindow(IntPtr windowHandle, bool scheduleRetry)
        {
            if (!IsTargetWindow(windowHandle))
            {
                return;
            }

            ApplyIdentityAndIcons(windowHandle);
            lock (Gate)
            {
                sawTargetWindow = true;
                if (startupTimer != null)
                {
                    startupTimer.Change(Timeout.Infinite, Timeout.Infinite);
                }
                if (exitTimer != null)
                {
                    exitTimer.Change(Timeout.Infinite, Timeout.Infinite);
                }
                if (IsWindowVisible(windowHandle))
                {
                    VisibleTargetWindows.Add(windowHandle);
                }
                if (scheduleRetry)
                {
                    ScheduleDelayedApply(windowHandle);
                }
            }
        }

        private static bool IsTargetWindow(IntPtr windowHandle)
        {
            if (!IsWindow(windowHandle) || GetAncestor(windowHandle, GaRoot) != windowHandle)
            {
                return false;
            }

            long style = GetWindowLongPtr(windowHandle, GwlStyle).ToInt64();
            if ((style & WsChild) != 0)
            {
                return false;
            }

            StringBuilder className = new StringBuilder(128);
            if (GetClassName(windowHandle, className, className.Capacity) == 0 ||
                !className.ToString().StartsWith("Chrome_WidgetWin_", StringComparison.Ordinal))
            {
                return false;
            }

            uint processId;
            GetWindowThreadProcessId(windowHandle, out processId);
            return processId != 0 && IsMatchingCodeProcess((int)processId);
        }

        private static bool IsMatchingCodeProcess(int processId)
        {
            lock (Gate)
            {
                if (MatchingProcessIds.Contains(processId))
                {
                    return true;
                }
            }

            try
            {
                using (Process process = Process.GetProcessById(processId))
                {
                    if (!String.Equals(process.ProcessName, "Code", StringComparison.OrdinalIgnoreCase))
                    {
                        return false;
                    }
                    try
                    {
                        string executablePath = NormalizePath(process.MainModule.FileName);
                        if (!String.Equals(executablePath, codeExecutable, StringComparison.OrdinalIgnoreCase))
                        {
                            return false;
                        }
                    }
                    catch
                    {
                        // Command-line matching below remains instance-specific
                        // if Windows blocks MainModule inspection.
                    }
                }

                string query = "SELECT CommandLine FROM Win32_Process WHERE ProcessId = " + processId;
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(query))
                using (ManagementObjectCollection results = searcher.Get())
                {
                    foreach (ManagementObject result in results)
                    {
                        using (result)
                        {
                            string commandLine = Convert.ToString(result["CommandLine"]);
                            if (!String.IsNullOrEmpty(commandLine) &&
                                commandLine.IndexOf(userDataDirectory, StringComparison.OrdinalIgnoreCase) >= 0)
                            {
                                lock (Gate)
                                {
                                    MatchingProcessIds.Add(processId);
                                }
                                return true;
                            }
                        }
                    }
                }
            }
            catch
            {
            }

            return false;
        }

        private static void ApplyIdentityAndIcons(IntPtr windowHandle)
        {
            SetWindowAppUserModelId(windowHandle, appUserModelId);
            SendMessage(windowHandle, WmSetIcon, new IntPtr(IconSmall), smallIcon);
            SendMessage(windowHandle, WmSetIcon, new IntPtr(IconSmall2), smallIcon);
            SendMessage(windowHandle, WmSetIcon, new IntPtr(IconBig), largeIcon);
        }

        private static void SetWindowAppUserModelId(IntPtr windowHandle, string value)
        {
            Guid interfaceId = typeof(IPropertyStore).GUID;
            IPropertyStore propertyStore = null;
            PropVariant propertyValue = PropVariant.FromString(value);
            try
            {
                int result = SHGetPropertyStoreForWindow(windowHandle, ref interfaceId, out propertyStore);
                if (result == 0 && propertyStore != null)
                {
                    PropertyKey key = AppUserModelIdKey;
                    propertyStore.SetValue(ref key, ref propertyValue);
                    propertyStore.Commit();
                }
            }
            catch
            {
            }
            finally
            {
                propertyValue.Clear();
                if (propertyStore != null)
                {
                    Marshal.FinalReleaseComObject(propertyStore);
                }
            }
        }

        private static void ScheduleDelayedApply(IntPtr windowHandle)
        {
            Timer retryTimer;
            if (RetryTimers.TryGetValue(windowHandle, out retryTimer))
            {
                retryTimer.Change(1500, Timeout.Infinite);
                return;
            }

            retryTimer = new Timer(
                delegate(object state)
                {
                    PostThreadMessage(messageThreadId, WmApplyIcon, (IntPtr)state, IntPtr.Zero);
                },
                windowHandle,
                1500,
                Timeout.Infinite
            );
            RetryTimers[windowHandle] = retryTimer;
        }

        private static void CompleteDelayedApply(IntPtr windowHandle)
        {
            lock (Gate)
            {
                Timer retryTimer;
                if (RetryTimers.TryGetValue(windowHandle, out retryTimer))
                {
                    retryTimer.Dispose();
                    RetryTimers.Remove(windowHandle);
                }
            }
            TryApplyToTargetWindow(windowHandle, false);
        }

        private static void HandleDestroyedWindow(IntPtr windowHandle)
        {
            lock (Gate)
            {
                VisibleTargetWindows.Remove(windowHandle);
                Timer retryTimer;
                if (RetryTimers.TryGetValue(windowHandle, out retryTimer))
                {
                    retryTimer.Dispose();
                    RetryTimers.Remove(windowHandle);
                }
                if (sawTargetWindow && VisibleTargetWindows.Count == 0)
                {
                    if (exitTimer == null)
                    {
                        exitTimer = new Timer(delegate { RequestQuit(); }, null, 5000, Timeout.Infinite);
                    }
                    else
                    {
                        exitTimer.Change(5000, Timeout.Infinite);
                    }
                }
            }
        }

        private static void RequestQuit()
        {
            if (messageThreadId != 0)
            {
                PostThreadMessage(messageThreadId, WmQuit, IntPtr.Zero, IntPtr.Zero);
            }
        }

        private static void DisposeTimers()
        {
            lock (Gate)
            {
                if (startupTimer != null)
                {
                    startupTimer.Dispose();
                    startupTimer = null;
                }
                if (exitTimer != null)
                {
                    exitTimer.Dispose();
                    exitTimer = null;
                }
                foreach (Timer retryTimer in RetryTimers.Values)
                {
                    retryTimer.Dispose();
                }
                RetryTimers.Clear();
            }
        }

        private static void ReleaseIcons()
        {
            if (smallIcon != IntPtr.Zero)
            {
                DestroyIcon(smallIcon);
                smallIcon = IntPtr.Zero;
            }
            if (largeIcon != IntPtr.Zero)
            {
                DestroyIcon(largeIcon);
                largeIcon = IntPtr.Zero;
            }
        }

        private delegate void WinEventDelegate(
            IntPtr hook,
            uint eventType,
            IntPtr windowHandle,
            int objectId,
            int childId,
            uint eventThread,
            uint eventTime
        );

        private delegate bool EnumWindowsDelegate(IntPtr windowHandle, IntPtr parameter);

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeMessage
        {
            public IntPtr WindowHandle;
            public uint Message;
            public IntPtr WParam;
            public IntPtr LParam;
            public uint Time;
            public NativePoint Point;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct NativePoint
        {
            public int X;
            public int Y;
        }

        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        private struct PropertyKey
        {
            public Guid FormatId;
            public uint PropertyId;

            public PropertyKey(Guid formatId, uint propertyId)
            {
                FormatId = formatId;
                PropertyId = propertyId;
            }
        }

        [StructLayout(LayoutKind.Explicit, Size = 16)]
        private struct PropVariant
        {
            [FieldOffset(0)]
            public ushort VariantType;

            [FieldOffset(8)]
            public IntPtr PointerValue;

            public static PropVariant FromString(string value)
            {
                PropVariant variant = new PropVariant();
                variant.VariantType = 31;
                variant.PointerValue = Marshal.StringToCoTaskMemUni(value);
                return variant;
            }

            public void Clear()
            {
                PropVariantClear(ref this);
            }
        }

        [ComImport]
        [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
        [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IPropertyStore
        {
            [PreserveSig]
            int GetCount(out uint propertyCount);

            [PreserveSig]
            int GetAt(uint propertyIndex, out PropertyKey key);

            [PreserveSig]
            int GetValue(ref PropertyKey key, out PropVariant value);

            [PreserveSig]
            int SetValue(ref PropertyKey key, ref PropVariant value);

            [PreserveSig]
            int Commit();
        }

        [DllImport("user32.dll")]
        private static extern IntPtr SetWinEventHook(
            uint eventMinimum,
            uint eventMaximum,
            IntPtr hookModule,
            WinEventDelegate callback,
            uint processId,
            uint threadId,
            uint flags
        );

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool UnhookWinEvent(IntPtr hook);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool EnumWindows(EnumWindowsDelegate callback, IntPtr parameter);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsWindow(IntPtr windowHandle);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsWindowVisible(IntPtr windowHandle);

        [DllImport("user32.dll")]
        private static extern IntPtr GetAncestor(IntPtr windowHandle, uint flags);

        [DllImport("user32.dll", EntryPoint = "GetWindowLongPtr")]
        private static extern IntPtr GetWindowLongPtr64(IntPtr windowHandle, int index);

        [DllImport("user32.dll", EntryPoint = "GetWindowLong")]
        private static extern IntPtr GetWindowLong32(IntPtr windowHandle, int index);

        private static IntPtr GetWindowLongPtr(IntPtr windowHandle, int index)
        {
            return IntPtr.Size == 8
                ? GetWindowLongPtr64(windowHandle, index)
                : GetWindowLong32(windowHandle, index);
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr windowHandle, StringBuilder className, int maximumCount);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr windowHandle, out uint processId);

        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        private static extern IntPtr SendMessage(IntPtr windowHandle, uint message, IntPtr parameter, IntPtr value);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr LoadImage(
            IntPtr instance,
            string name,
            uint imageType,
            int width,
            int height,
            uint loadFlags
        );

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool DestroyIcon(IntPtr icon);

        [DllImport("user32.dll")]
        private static extern int GetSystemMetrics(int index);

        [DllImport("user32.dll")]
        private static extern int GetMessage(out NativeMessage message, IntPtr windowHandle, uint minimum, uint maximum);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool PeekMessage(out NativeMessage message, IntPtr windowHandle, uint minimum, uint maximum, uint removeMessage);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool TranslateMessage([In] ref NativeMessage message);

        [DllImport("user32.dll")]
        private static extern IntPtr DispatchMessage([In] ref NativeMessage message);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool PostThreadMessage(uint threadId, uint message, IntPtr parameter, IntPtr value);

        [DllImport("kernel32.dll")]
        private static extern uint GetCurrentThreadId();

        [DllImport("shell32.dll")]
        private static extern int SHGetPropertyStoreForWindow(
            IntPtr windowHandle,
            ref Guid interfaceId,
            [Out, MarshalAs(UnmanagedType.Interface)] out IPropertyStore propertyStore
        );

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PropVariant variant);
    }
}
