// Tray icon plus the window that shows the child desktop.
// The Remote Desktop hosting is adapted from child-desktop-kit by CiprianCodes (MIT, see LICENSE-child-desktop-kit.txt).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace AgentDesktop
{
    [ComImport, Guid("302D8188-0052-4807-806A-362B628F9AC5"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMsRdpExtendedSettings
    {
        void SetProperty([MarshalAs(UnmanagedType.BStr)] string name, [In] ref object value);
        object GetProperty([MarshalAs(UnmanagedType.BStr)] string name);
    }

    [ComImport, Guid("336D5562-EFA8-482E-8CB3-C5C0FC7A7DB6"), InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
    public interface IMsTscAxEvents
    {
        [DispId(4)] void OnDisconnected(int discReason);
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public class RdpEvents : IMsTscAxEvents
    {
        readonly Tray tray;
        public RdpEvents(Tray tray) { this.tray = tray; }
        public void OnDisconnected(int discReason) { tray.OnDisconnected(discReason); }
    }

    public class RdpControl : AxHost
    {
        ConnectionPointCookie events;
        readonly Tray tray;
        public RdpControl(Tray tray) : base("8b918b82-7985-4c24-89df-c33ad2bbfbcd") { this.tray = tray; }
        public object Client { get { return GetOcx(); } }
        protected override void CreateSink() { events = new ConnectionPointCookie(GetOcx(), new RdpEvents(tray), typeof(IMsTscAxEvents)); }
        protected override void DetachSink() { if (events != null) { events.Disconnect(); events = null; } }
    }

    public class Tray : Form
    {
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
        [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(IntPtr h, int id, uint modifiers, uint key);
        [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);

        // Supplied by tray.ps1.
        public Func<int> ChildSession;
        public Func<int, bool> ChildActive;
        public Func<int, bool> ChildUnlocked;
        public Func<bool> HelperRunning;
        public Action<int> StartHelper;
        public Action SignOut;
        public Action<bool> SetReady;
        public Action<string> Log;
        public string PowerShell, DesktopScript;

        readonly RdpControl rdp;
        readonly NotifyIcon icon = new NotifyIcon();
        readonly Timer timer = new Timer();
        readonly ToolStripMenuItem send = new ToolStripMenuItem("Send to agent desktop");
        readonly ToolStripMenuItem bring = new ToolStripMenuItem("Bring to this desktop");
        bool moving;
        bool ready, closing, ended;
        int tries;
        DateTime nextTry = DateTime.MinValue, closeStarted;

        public static void UseSharpPixels() { SetProcessDPIAware(); }

        public Tray()
        {
            Text = "Agent desktop";
            ClientSize = new Size(1280, 720);
            StartPosition = FormStartPosition.CenterScreen;
            rdp = new RdpControl(this);
            ((System.ComponentModel.ISupportInitialize)rdp).BeginInit();
            rdp.Dock = DockStyle.Fill;
            Controls.Add(rdp);
            ((System.ComponentModel.ISupportInitialize)rdp).EndInit();

            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Items.Add("View screen", null, delegate { ShowScreen(); }).Font = new Font(menu.Font, FontStyle.Bold);
            menu.Items.Add("Hide screen", null, delegate { HideScreen(); });
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(send);
            menu.Items.Add(bring);
            menu.Items.Add(new ToolStripSeparator());
            menu.Opening += delegate { FillMenu(send, "main", "send"); FillMenu(bring, "agent", "bring"); };
            menu.Items.Add("Force close...", null, delegate { ForceClose(); });
            icon.ContextMenuStrip = menu;
            icon.MouseDoubleClick += delegate { ShowScreen(); };
            SetIcon(Color.Orange, "Agent desktop: waiting for you to sign in");
            icon.Visible = true;

            timer.Interval = 2000;
            timer.Tick += delegate { Check(); };
            Shown += delegate { Connect(); };
            FormClosing += OnFormClosing;
            FormClosed += delegate { timer.Stop(); icon.Visible = false; icon.Dispose(); };
        }

        // Every setting, without connecting yet.
        public void Prepare()
        {
            dynamic client = rdp.Client;
            client.Server = "localhost";
            client.UserName = Environment.UserName;
            client.Domain = Environment.UserDomainName;
            client.DesktopWidth = 1920;
            client.DesktopHeight = 1080;
            client.ColorDepth = 32;
            client.FullScreen = false;
            dynamic s = client.AdvancedSettings9;
            s.ContainerHandledFullScreen = true;
            s.SmartSizing = true;
            s.GrabFocusOnConnect = false;
            s.EnableAutoReconnect = false;
            s.EnableCredSspSupport = true;
            // Share nothing with the main desktop: what you copy there (passwords...) must not reach the agent.
            s.RedirectClipboard = false;
            s.RedirectDrives = false;
            s.RedirectPrinters = false;
            s.RedirectPorts = false;
            s.RedirectSmartCards = false;
            s.RedirectDevices = false;
            s.RedirectPOSDevices = false;
            s.AudioCaptureRedirectionMode = false;
            object yes = true;   // your own child session on this PC, never another computer
            ((IMsRdpExtendedSettings)rdp.Client).SetProperty("ConnectToChildSession", ref yes);
        }

        void Connect()
        {
            try
            {
                Prepare();
                Log("tray: connecting");
                ((dynamic)rdp.Client).Connect();
                timer.Start();
            }
            catch (Exception e)
            {
                Log("tray: could not connect: " + e.Message);
                MessageBox.Show(this, "Could not open the agent desktop:\n" + e.Message, Text);
                Quit();
            }
        }

        bool Connected()
        {
            try { return (int)((dynamic)rdp.Client).Connected == 1; } catch (Exception) { return false; }
        }

        void Check()
        {
            if (ended) return;
            timer.Stop();
            try
            {
                int child = ChildSession();
                if (closing)
                {
                    if (child < 0) Quit();
                    else if ((DateTime.Now - closeStarted).TotalSeconds > 60)
                    {
                        closing = false;
                        Log("tray: sign-out did not finish");
                        SetIcon(Color.Red, "Agent desktop: could not close");
                        ShowScreen();
                    }
                    return;
                }
                if (!Connected() || child < 0 || !ChildActive(child)) { SetReady(false); return; }
                if (HelperRunning())
                {
                    if (!ready)
                    {
                        ready = true;
                        SetReady(true);
                        tries = 0;
                        Log("tray: ready");
                        SetIcon(Color.LimeGreen, "Agent desktop: running");
                        HideScreen();
                        icon.ShowBalloonTip(4000, "Agent desktop is running", "Right-click this icon to view the screen or force close it.", ToolTipIcon.Info);
                    }
                    return;
                }
                if (ready) { ready = false; SetReady(false); SetIcon(Color.Orange, "Agent desktop: agent control stopped"); }
                if (DateTime.Now < nextTry || !SignedIn(child) || !ChildUnlocked(child)) return;
                if (tries >= 3) { SetIcon(Color.Red, "Agent desktop: agent control does not start"); return; }
                tries++;
                nextTry = DateTime.Now.AddSeconds(20);
                Log("tray: starting the helper in session " + child);
                StartHelper(child);
            }
            catch (Exception e) { Log("tray: " + e.Message); }
            finally { if (!ended) timer.Start(); }
        }

        static bool SignedIn(int session)
        {
            foreach (Process p in Process.GetProcessesByName("explorer")) using (p) if (p.SessionId == session) return true;
            return false;
        }

        // ---- Moving windows. The work is done by desktop.ps1 in its own process, so the tray never hangs. ----

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            // Ctrl+Alt+Page Down, no repeat while held. The menu still works if another program owns it.
            if (RegisterHotKey(Handle, 1, 0x4003, 0x22)) send.ToolTipText = "Front window: Ctrl+Alt+Page Down";
            else if (Log != null) Log("tray: Ctrl+Alt+Page Down is used by another program");
        }

        protected override void OnHandleDestroyed(EventArgs e) { UnregisterHotKey(Handle, 1); base.OnHandleDestroyed(e); }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x312)
            {
                // In the agent's screen the key brings its front window here; anywhere else it sends yours there.
                IntPtr front = GetAncestor(GetForegroundWindow(), 3);
                if (front == Handle) MoveWindow("bring", "front"); else MoveWindow("send", front.ToInt64().ToString());
            }
            base.WndProc(ref m);
        }

        void Run(string arguments, Action<bool, string> done)
        {
            Process p = new Process();
            p.StartInfo = new ProcessStartInfo(PowerShell, "-NoProfile -ExecutionPolicy Bypass -File \"" + DesktopScript + "\" " + arguments);
            p.StartInfo.UseShellExecute = false;
            p.StartInfo.CreateNoWindow = true;
            p.StartInfo.RedirectStandardOutput = true;
            p.StartInfo.EnvironmentVariables["AGENT_DESKTOP_JSON"] = "1";
            string text = "";
            p.OutputDataReceived += delegate(object o, DataReceivedEventArgs e) { text += e.Data; };
            p.EnableRaisingEvents = true;
            p.Exited += delegate
            {
                p.WaitForExit();   // until all output has arrived
                p.Dispose();
                bool ok = false; string result = "No answer";
                try
                {
                    Dictionary<string, object> reply = new System.Web.Script.Serialization.JavaScriptSerializer().Deserialize<Dictionary<string, object>>(text);
                    ok = (bool)reply["ok"]; result = (string)reply["result"];
                }
                catch (Exception) { }
                try { BeginInvoke(new Action(delegate { done(ok, result); })); } catch (InvalidOperationException) { }
            };
            p.Start();
            p.BeginOutputReadLine();
        }

        void FillMenu(ToolStripMenuItem menu, string side, string verb)
        {
            menu.DropDownItems.Clear();
            menu.Enabled = ready;
            if (!ready) return;
            menu.DropDownItems.Add("Looking...").Enabled = false;
            Run("movable " + side, delegate(bool ok, string result)
            {
                if (IsDisposed) return;
                menu.DropDownItems.Clear();
                object[] rows = new object[0];
                if (ok) try { rows = new System.Web.Script.Serialization.JavaScriptSerializer().Deserialize<object[]>(result); } catch (Exception) { }
                foreach (Dictionary<string, object> row in rows)
                {
                    string reason = (string)row["reason"], handle = row["handle"].ToString();
                    if (reason != "") continue;
                    string title = (string)row["title"];
                    if (title.Length > 70) title = title.Substring(0, 34) + "..." + title.Substring(title.Length - 33);
                    menu.DropDownItems.Add(title.Replace("&", "&&"), null, delegate { MoveWindow(verb, handle); });
                }
                if (menu.DropDownItems.Count == 0) menu.DropDownItems.Add(ok ? "Nothing that can be moved" : "Could not list the windows").Enabled = false;
            });
        }

        void MoveWindow(string verb, string number)
        {
            if (!ready) { Tell("The agent desktop is not running.", ToolTipIcon.Warning); return; }
            if (moving) { Tell("Another window is still being moved.", ToolTipIcon.Warning); return; }
            moving = true;
            Timer slow = new Timer();
            slow.Interval = 5000;
            slow.Tick += delegate
            {
                slow.Stop();
                Tell("Waiting for the window to close. If it asks about unsaved work, answer it" + (verb == "bring" ? " in \"View screen\"." : "."), ToolTipIcon.Info);
            };
            slow.Start();
            Run(verb + " " + number + " 120", delegate(bool ok, string result)
            {
                moving = false;
                slow.Dispose();
                Tell(ok ? (verb == "send" ? "Sent to the agent desktop." : "Brought to this desktop.") : result, ok ? ToolTipIcon.Info : ToolTipIcon.Warning);
            });
        }

        void Tell(string text, ToolTipIcon kind) { icon.ShowBalloonTip(4000, "Agent desktop", text, kind); }

        void ShowScreen()
        {
            ShowWindow(Handle, 9);
            SetForegroundWindow(Handle);
        }

        void HideScreen() { ShowWindow(Handle, 0); }

        void ForceClose()
        {
            if (closing) return;
            if (MessageBox.Show("Sign out the agent desktop?\n\nPrograms running in it are closed and unsaved work in them is lost. Your main desktop is not affected.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            Log("tray: force close");
            try
            {
                closing = true;
                closeStarted = DateTime.Now;
                if (ChildSession() < 0) { Quit(); return; }
                SetIcon(Color.Orange, "Agent desktop: closing");
                SignOut();
            }
            catch (Exception e)
            {
                closing = false;
                Log("tray: force close failed: " + e.Message);
                MessageBox.Show("Could not close it:\n" + e.Message, Text);
            }
        }

        // The X button only hides the window, except before sign-in, when it cancels.
        void OnFormClosing(object sender, FormClosingEventArgs e)
        {
            if (ended || e.CloseReason != CloseReason.UserClosing) return;
            if (Connected()) { e.Cancel = true; HideScreen(); }
        }

        public void OnDisconnected(int reason)
        {
            if (ended) return;
            Log("tray: disconnected, reason " + reason);
            BeginInvoke(new Action(delegate
            {
                // 1-3 are normal: closed here, signed out inside, or taken over by another window.
                if (reason > 3 && !closing)
                {
                    string why = "code " + reason;
                    try { dynamic c = rdp.Client; why = c.GetErrorDescription((uint)reason, (uint)c.ExtendedDisconnectReason); } catch (Exception) { }
                    MessageBox.Show("The agent desktop was disconnected: " + why, Text);
                }
                Quit();
            }));
        }

        void Quit()
        {
            if (ended) return;
            ended = true;
            SetReady(false);
            Log("tray: stopped");
            timer.Stop();
            Close();
        }

        void SetIcon(Color light, string text)
        {
            using (Bitmap b = new Bitmap(32, 32))
            {
                using (Graphics g = Graphics.FromImage(b))
                {
                    g.Clear(Color.Transparent);
                    g.FillRectangle(Brushes.White, 1, 3, 30, 21);
                    using (Brush dark = new SolidBrush(Color.FromArgb(30, 40, 60))) g.FillRectangle(dark, 4, 6, 24, 15);
                    g.FillRectangle(Brushes.White, 12, 24, 8, 3);
                    g.FillRectangle(Brushes.White, 8, 27, 16, 3);
                    using (Brush l = new SolidBrush(light)) g.FillEllipse(l, 10, 7, 12, 12);
                }
                icon.Icon = Icon.FromHandle(b.GetHicon());
            }
            icon.Text = text;
        }
    }
}
