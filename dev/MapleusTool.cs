using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

// 메이플어스 통합 도구: 화면인식 사냥 + 키 매크로 녹화/재생 (메모리 접근 없음)
static class MapleusTool
{
    // ---------------------------------------------------------------- win32 --
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc cb, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);

    delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public IntPtr extra; }

    static readonly Color Bg = Color.FromArgb(13, 11, 22);
    static readonly Color PanelC = Color.FromArgb(22, 19, 39);
    static readonly Color Panel2 = Color.FromArgb(28, 24, 48);
    static readonly Color TextC = Color.FromArgb(234, 230, 247);
    static readonly Color Muted = Color.FromArgb(155, 147, 184);
    static readonly Color Accent = Color.FromArgb(124, 77, 255);
    static readonly Color Good = Color.FromArgb(74, 222, 128);
    static readonly Color Bad = Color.FromArgb(239, 68, 68);
    static readonly Color Line = Color.FromArgb(42, 36, 64);

    static Form form;
    static TextBox logBox;
    static Label lblState, lblGame, lblHp, lblTarget, lblRecState;
    static ComboBox cbMap;
    static Label[] slotLbl = new Label[5];
    static string recTarget = null;
    static Bitmap template;
    static ComboBox cbMobTpl;
    static NumericUpDown numMobMax;
    static NumericUpDown numMobTol;
    static CheckBox chkShowMob, chkShowChar, chkShowMotion;
    static Label lblTplStatus;
    static Bitmap tplMob;
    static Bitmap tplGather;
    static Bitmap tplRuneObj;
    static TextBox txtRuneInteract;
    static NumericUpDown numRuneReach, numRuneMove;
    static CheckBox chkRuneWalk, chkRuneReturn;
    static Label lblRuneObj;
    static int runeCooldownUntil;
    static TextBox txtGatherKey, txtGatherLeft, txtGatherRight;
    static NumericUpDown numGatherReach, numGatherRepeat, numGatherWait, numGatherMove, numGatherTol;
    static CheckBox chkGatherChar, chkGatherPatrol;
    static Label lblGatherTpl, lblGatherState;
    static bool gathering;
    static Thread gatherThread;
    static string templateName = "";
    static ComboBox cbTpl;
    static NumericUpDown numTplTol;
    static Label lblTpl;
    static double lastTplScore = 999;
    static Point lastTplPos = Point.Empty;
    static int recSlot = -1;
    static int lastSlotIdx = 0;
    static ComboBox cbLoops2;
    static Label lblSlotState;
    static System.Windows.Forms.Timer schedTimer;
    static bool schedOn;
    static CheckBox chkSched;
    static NumericUpDown numSchedMin;
    static Label lblSched;

    // vision
    static PictureBox preview;
    static NumericUpDown numWalk, numAttack, numPause, numJitter, numHpMin, numColorTol;
    static TextBox txtLeft, txtRight, txtAttack, txtJump, txtPotion;
    static CheckBox chkOnlyOnTarget, chkPotion;
    static CheckBox chkCrop;
    static Label lblRuneTpl;
    static Label lblArrowTpl;
    static Label lblSolve;
    static TextBox txtRuneConfirm;
    static TextBox txtOcrLang;
    static NumericUpDown numRuneTol;
    static NumericUpDown numCapWait;
    static CheckBox chkAutoSolve;
    static IntPtr gameHwnd;
    static Rectangle hpRect = Rectangle.Empty, targetRect = Rectangle.Empty;
    static Color targetColor = Color.Empty;
    static string drawMode = "";
    static Bitmap lastFrame;
    static volatile bool hunting;
    static Thread huntThread;

    // macro
    static ListBox lstMacros;
    static ComboBox cbLoops;
    static volatile bool recording, playing;
    static List<Rec> events = new List<Rec>();
    static Stopwatch recWatch = new Stopwatch();
    static IntPtr hook = IntPtr.Zero;
    static HookProc hookProc;
    static Thread playThread;

    struct Rec { public int vk; public bool down; public int ms; }

    [STAThread]
    static void Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.ThreadException += (s, e) =>
        {
            try { File.AppendAllText(Path.Combine(AppDir, "crash.log"), DateTime.Now + " THREAD " + e.Exception + "\r\n"); } catch { }
            Log("오류: " + e.Exception.Message);
        };
        AppDomain.CurrentDomain.UnhandledException += (s, e) =>
        {
            try { File.AppendAllText(Path.Combine(AppDir, "crash.log"), DateTime.Now + " DOMAIN " + e.ExceptionObject + "\r\n"); } catch { }
        };
        Build();
        if (args != null && args.Length >= 2 && args[0].ToLower() == "/import" && File.Exists(args[1]))
        {
            try { ImportProfileZip(Path.GetFullPath(args[1])); }
            catch (Exception ex) { Log("가져오기 실패: " + ex.Message); }
        }
        InstallHotkeyHook();
        var t = new System.Windows.Forms.Timer();
        t.Interval = 200;
        t.Tick += (s, e) => Tick();
        t.Start();
        var hk = new System.Windows.Forms.Timer();
        hk.Interval = 60;
        hk.Tick += (s, e) => Hotkeys();
        hk.Start();
        // 3시간마다 조용히 업데이트 확인 (장시간 켜두는 경우에도 패치 적용)
        var up = new System.Windows.Forms.Timer();
        up.Interval = 3 * 60 * 60 * 1000;
        up.Tick += (s, e) => CheckUpdate(true);
        up.Start();
        Application.Run(form);
    }

    // ------------------------------------------------------------------ ui --
    static Button Btn(string text, int x, int y, int w, int h)
    {
        var b = new Button();
        b.Text = text; b.Location = new Point(x, y); b.Size = new Size(w, h);
        b.FlatStyle = FlatStyle.Flat; b.BackColor = PanelC; b.ForeColor = TextC;
        b.FlatAppearance.BorderColor = Line; b.Cursor = Cursors.Hand;
        return b;
    }

    static Label Lbl(string s, int x, int y, Color c)
    {
        var l = new Label();
        l.Text = s; l.Location = new Point(x, y); l.AutoSize = true; l.ForeColor = c;
        return l;
    }

    static TextBox Box(string v, int x, int y, int w)
    {
        var b = new TextBox();
        b.Text = v; b.Location = new Point(x, y); b.Width = w;
        b.BackColor = PanelC; b.ForeColor = TextC; b.BorderStyle = BorderStyle.FixedSingle;
        return b;
    }

    static NumericUpDown Num(int x, int y, int w, int min, int max, int v)
    {
        var n = new NumericUpDown();
        n.Location = new Point(x, y); n.Width = w; n.Minimum = min; n.Maximum = max; n.Value = v;
        n.BackColor = PanelC; n.ForeColor = TextC; n.BorderStyle = BorderStyle.FixedSingle;
        return n;
    }

    static string AppDir { get { return Path.GetDirectoryName(Application.ExecutablePath); } }

    static NotifyIcon tray;

    static void ShowSettingsDialog()
    {
        var dlg = new Form();
        dlg.Text = "설정 공유";
        dlg.ClientSize = new Size(430, 210);
        dlg.StartPosition = FormStartPosition.CenterParent;
        dlg.FormBorderStyle = FormBorderStyle.FixedDialog;
        dlg.MaximizeBox = false; dlg.MinimizeBox = false;
        dlg.BackColor = Bg; dlg.ForeColor = TextC;
        dlg.Font = new Font("Malgun Gothic", 9.5f);

        var b1 = Btn("설정 올리기", 16, 18, 190, 38);
        b1.BackColor = Accent; b1.ForeColor = Color.White;
        b1.Click += (s, e) => UploadProfileCloud();
        dlg.Controls.Add(b1);

        var b2 = Btn("설정 받기", 216, 18, 190, 38);
        b2.BackColor = Accent; b2.ForeColor = Color.White;
        b2.Click += (s, e) => DownloadProfileCloud();
        dlg.Controls.Add(b2);

        var b3 = Btn("파일로 내보내기", 16, 66, 190, 34);
        b3.Click += (s, e) => ExportProfile();
        dlg.Controls.Add(b3);

        var b4 = Btn("파일에서 가져오기", 216, 66, 190, 34);
        b4.Click += (s, e) => ImportProfile();
        dlg.Controls.Add(b4);

        var b5 = Btn("닫기", 16, 118, 390, 34);
        b5.Click += (s, e) => dlg.Close();
        dlg.Controls.Add(b5);

        dlg.Controls.Add(Lbl("설정 올리기 → 다른 PC에서 설정 받기 (매크로·템플릿·학습 글자·영역 설정)", 16, 164, Muted));
        dlg.ShowDialog(form);
    }

    static void ShowMain()
    {
        try
        {
            form.Show();
            form.WindowState = FormWindowState.Normal;
            form.Activate();
            form.BringToFront();
        }
        catch { }
    }

    static void Build()
    {
        form = new Form();
        form.Text = "메이플어스 통합 도구";
        form.ClientSize = new Size(1290, 880);
        form.MinimumSize = new Size(1100, 720);
        form.StartPosition = FormStartPosition.CenterScreen;
        form.BackColor = Bg; form.ForeColor = TextC;
        form.Font = new Font("Malgun Gothic", 9.5f);

        // 트레이 아이콘 + 최소화하면 트레이로 (화면을 가리지 않게)
        tray = new NotifyIcon();
        tray.Icon = System.Drawing.SystemIcons.Application;
        tray.Text = "메이플어스 통합 도구";
        tray.Visible = true;
        var menu = new ContextMenu();
        menu.MenuItems.Add("열기", (s, e) => ShowMain());
        menu.MenuItems.Add("사냥 시작", (s, e) => { if (!hunting) StartHunt(); });
        menu.MenuItems.Add("사냥 정지", (s, e) => { if (hunting) StopHunt(); });
        menu.MenuItems.Add("재생 정지", (s, e) => { if (playing) StopPlay(); });
        menu.MenuItems.Add("-");
        menu.MenuItems.Add("종료", (s, e) => { try { tray.Visible = false; } catch { } Application.Exit(); });
        tray.ContextMenu = menu;
        tray.DoubleClick += (s, e) => ShowMain();
        form.Resize += (s, e) =>
        {
            if (form.WindowState == FormWindowState.Minimized)
            {
                form.Hide();
                try { tray.ShowBalloonTip(1500, "메이플어스 통합 도구", "백그라운드에서 계속 동작합니다 (트레이 아이콘 더블클릭 = 열기)", ToolTipIcon.Info); } catch { }
            }
        };

        var head = new Panel();
        head.Dock = DockStyle.Top; head.Height = 58; head.BackColor = PanelC;
        var title = new Label();
        title.Text = "메이플어스 통합 도구";
        title.Font = new Font("Malgun Gothic", 14f, FontStyle.Bold);
        title.ForeColor = Color.FromArgb(120, 220, 240);
        title.Location = new Point(16, 14); title.AutoSize = true;
        head.Controls.Add(title);
        lblGame = Lbl("대상: -", 340, 20, Muted);
        head.Controls.Add(lblGame);

        var tabs = new TabControl();
        tabs.Appearance = TabAppearance.FlatButtons;
        tabs.ItemSize = new Size(1, 1);
        tabs.SizeMode = TabSizeMode.Fixed;
        tabs.Multiline = false;
        tabs.Dock = DockStyle.Fill;
        tabs.Font = new Font("Malgun Gothic", 9.5f, FontStyle.Bold);
        form.Controls.Add(tabs);
        form.Controls.Add(head);   // 헤더를 나중에 추가해야 탭이 헤더 아래에서 시작한다
        head.BringToFront();

        var bHunt = new Button();
        bHunt.Text = "사냥"; bHunt.Location = new Point(470, 14); bHunt.Size = new Size(96, 30);
        bHunt.FlatStyle = FlatStyle.Flat; bHunt.BackColor = Panel2; bHunt.ForeColor = TextC;
        bHunt.FlatAppearance.BorderColor = Line;
        bHunt.Click += (s, e) => tabs.SelectedIndex = 0;
        head.Controls.Add(bHunt);

        var bGather = new Button();
        bGather.Text = "채집"; bGather.Location = new Point(572, 14); bGather.Size = new Size(96, 30);
        bGather.FlatStyle = FlatStyle.Flat; bGather.BackColor = Panel2; bGather.ForeColor = TextC;
        bGather.FlatAppearance.BorderColor = Line;
        bGather.Click += (s, e) => tabs.SelectedIndex = 1;
        head.Controls.Add(bGather);
        var bSlot = new Button();
        bSlot.Text = "맵 슬롯"; bSlot.Location = new Point(674, 14); bSlot.Size = new Size(96, 30);
        bSlot.FlatStyle = FlatStyle.Flat; bSlot.BackColor = Panel2; bSlot.ForeColor = TextC;
        bSlot.FlatAppearance.BorderColor = Line;
        bSlot.Click += (s, e) => tabs.SelectedIndex = 2;
        head.Controls.Add(bSlot);
        var bRune = new Button();
        bRune.Text = "룬/거탐"; bRune.Location = new Point(776, 14); bRune.Size = new Size(96, 30);
        bRune.FlatStyle = FlatStyle.Flat; bRune.BackColor = Panel2; bRune.ForeColor = TextC;
        bRune.FlatAppearance.BorderColor = Line;
        bRune.Click += (s, e) => tabs.SelectedIndex = 4;
        head.Controls.Add(bRune);
        var bUpd = new Button();
        bUpd.Text = "업데이트"; bUpd.Location = new Point(980, 14); bUpd.Size = new Size(96, 30);
        bUpd.FlatStyle = FlatStyle.Flat; bUpd.BackColor = Panel2; bUpd.ForeColor = TextC;
        bUpd.FlatAppearance.BorderColor = Line;
        bUpd.Click += (s, e) => CheckUpdate(false);
        head.Controls.Add(bUpd);
        var bDet = new Button();
        bDet.Text = "인식"; bDet.Location = new Point(878, 14); bDet.Size = new Size(96, 30);
        bDet.FlatStyle = FlatStyle.Flat; bDet.BackColor = Panel2; bDet.ForeColor = TextC;
        bDet.FlatAppearance.BorderColor = Line;
        bDet.Click += (s, e) => tabs.SelectedIndex = 3;
        head.Controls.Add(bDet);
        var bLogTab = new Button();
        bLogTab.Text = "로그"; bLogTab.Location = new Point(1082, 14); bLogTab.Size = new Size(96, 30);        bLogTab.FlatStyle = FlatStyle.Flat; bLogTab.BackColor = Panel2; bLogTab.ForeColor = TextC;
        bLogTab.FlatAppearance.BorderColor = Line;
        bLogTab.Click += (s, e) =>
        {
            try
            {
                string p = Path.Combine(AppDir, "mapleus.log");
                if (File.Exists(p)) Process.Start("notepad.exe", "\"" + p + "\"");
                else Log("로그 파일이 아직 없습니다");
            }
            catch (Exception ex) { Log("로그 열기 실패: " + ex.Message); }
        };
        head.Controls.Add(bLogTab);

        var bSettings = new Button();
        bSettings.Text = "설정";
        bSettings.Location = new Point(1182, 14); bSettings.Size = new Size(96, 30);
        bSettings.FlatStyle = FlatStyle.Flat; bSettings.BackColor = Panel2; bSettings.ForeColor = TextC;
        bSettings.FlatAppearance.BorderColor = Line;
        bSettings.Click += (s, e) => ShowSettingsDialog();
        head.Controls.Add(bSettings);

        // ---- tab: hunt ----
        var hunt = new TabPage("  사냥(화면인식)  ");
        hunt.BackColor = Bg;
        tabs.TabPages.Add(hunt);

        var bottom = new Panel();
        bottom.Dock = DockStyle.Bottom;
        bottom.Height = 196;
        bottom.BackColor = Bg;
        hunt.Controls.Add(bottom);

        preview = new PictureBox();
        preview.Dock = DockStyle.None;
        preview.Anchor = AnchorStyles.None;
        preview.SizeMode = PictureBoxSizeMode.Zoom;
        preview.BackColor = Color.Black;
        preview.BorderStyle = BorderStyle.FixedSingle;
        preview.Margin = new Padding(0);
        preview.MouseDown += PreviewDown;
        preview.MouseUp += PreviewUp;
        preview.Paint += PreviewPaint;
        preview.DoubleClick += (s, e) => ToggleBig();
        hunt.Controls.Add(preview);
        preview.BringToFront();
        hunt.Resize += (s, e) => { preview.SetBounds(0, 0, Math.Max(120, hunt.ClientSize.Width), Math.Max(120, hunt.ClientSize.Height - 196)); };
        hunt.HandleCreated += (s, e) => { preview.SetBounds(0, 0, Math.Max(120, hunt.ClientSize.Width), Math.Max(120, hunt.ClientSize.Height - 196)); };

        int y1 = 8, y2 = 48, y3 = 88, y4 = 128;

        bottom.Controls.Add(Lbl("이동키", 12, y1 + 4, Muted));
        txtLeft = Box("Left", 58, y1, 58); bottom.Controls.Add(txtLeft);
        txtRight = Box("Right", 122, y1, 58); bottom.Controls.Add(txtRight);
        bottom.Controls.Add(Lbl("공격", 190, y1 + 4, Muted));
        txtAttack = Box("Ctrl", 228, y1, 58); bottom.Controls.Add(txtAttack);
        bottom.Controls.Add(Lbl("점프", 296, y1 + 4, Muted));
        txtJump = Box("Alt", 334, y1, 58); bottom.Controls.Add(txtJump);
        bottom.Controls.Add(Lbl("포션", 402, y1 + 4, Muted));
        txtPotion = Box("1", 440, y1, 58); bottom.Controls.Add(txtPotion);

        bottom.Controls.Add(Lbl("HP최소%", 514, y1 + 4, Muted));
        numHpMin = Num(580, y1, 56, 0, 100, 35); bottom.Controls.Add(numHpMin);
        bottom.Controls.Add(Lbl("색오차", 648, y1 + 4, Muted));
        numColorTol = Num(700, y1, 56, 5, 200, 45); bottom.Controls.Add(numColorTol);

        chkOnlyOnTarget = new CheckBox();
        chkOnlyOnTarget.Text = "대상 감지 시에만 공격";
        chkOnlyOnTarget.Checked = true;
        chkOnlyOnTarget.ForeColor = TextC;
        chkOnlyOnTarget.AutoSize = true;
        chkOnlyOnTarget.Location = new Point(772, y1 - 4);
        bottom.Controls.Add(chkOnlyOnTarget);

        chkPotion = new CheckBox();
        chkPotion.Text = "HP 낮으면 포션";
        chkPotion.Checked = true;
        chkPotion.ForeColor = TextC;
        chkPotion.AutoSize = true;
        chkPotion.Location = new Point(772, y1 + 18);
        bottom.Controls.Add(chkPotion);

        bottom.Controls.Add(Lbl("이동(ms)", 12, y2 + 4, Muted));
        numWalk = Num(80, y2, 70, 100, 10000, 500); bottom.Controls.Add(numWalk);
        bottom.Controls.Add(Lbl("공격수", 160, y2 + 4, Muted));
        numAttack = Num(214, y2, 56, 1, 20, 2); bottom.Controls.Add(numAttack);
        bottom.Controls.Add(Lbl("쉼(ms)", 282, y2 + 4, Muted));
        numPause = Num(338, y2, 70, 0, 10000, 150); bottom.Controls.Add(numPause);
        bottom.Controls.Add(Lbl("지터", 420, y2 + 4, Muted));
        numJitter = Num(460, y2, 56, 0, 2000, 60); bottom.Controls.Add(numJitter);

        var bHp = Btn("HP 영역", 534, y2 - 2, 96, 28);
        bHp.Click += (s, e) => OpenPicker("hp");
        bottom.Controls.Add(bHp);
        var bTg = Btn("대상 영역", 636, y2 - 2, 96, 28);
        bTg.Click += (s, e) => OpenPicker("target");
        bottom.Controls.Add(bTg);
        var bLearn = Btn("색 학습", 738, y2 - 2, 96, 28);
        bLearn.Click += (s, e) => LearnColor();
        bottom.Controls.Add(bLearn);
        var bClear = Btn("초기화", 840, y2 - 2, 88, 28);
        bClear.Click += (s, e) => { hpRect = Rectangle.Empty; targetRect = Rectangle.Empty; Log("영역 초기화"); };
        bottom.Controls.Add(bClear);

        var bStart = Btn("사냥 시작 (F5)", 940, y2 - 4, 150, 32);
        bStart.BackColor = Accent; bStart.ForeColor = Color.White;
        bStart.Click += (s, e) => StartHunt();
        bottom.Controls.Add(bStart);
        var bStop = Btn("정지 (F6)", 1096, y2 - 4, 120, 32);
        bStop.Click += (s, e) => StopHunt();
        bottom.Controls.Add(bStop);

        lblState = Lbl("정지", 12, y4 + 4, Bad);
        bottom.Controls.Add(lblState);
        lblHp = Lbl("HP: -", 90, y4 + 4, Muted); bottom.Controls.Add(lblHp);
        lblTarget = Lbl("대상: -", 220, y4 + 4, Muted); bottom.Controls.Add(lblTarget);

        chkCrop = new CheckBox();
        chkCrop.Text = "자동크롭";
        chkCrop.Checked = false;
        chkCrop.ForeColor = TextC;
        chkCrop.AutoSize = true;
        chkCrop.Location = new Point(1180, y4 + 2);
        bottom.Controls.Add(chkCrop);
        var bBig = Btn("크게 보기", 360, y4 - 2, 110, 28);
        bBig.Click += (s, e) => ToggleBig();
        bottom.Controls.Add(bBig);

        bottom.Controls.Add(Lbl("템플릿", 490, y4 + 4, Muted));
        cbTpl = new ComboBox();
        cbTpl.Location = new Point(544, y4);
        cbTpl.Width = 170;
        cbTpl.DropDownStyle = ComboBoxStyle.DropDownList;
        cbTpl.BackColor = PanelC; cbTpl.ForeColor = TextC; cbTpl.FlatStyle = FlatStyle.Flat;
        cbTpl.SelectedIndexChanged += (s, e) => LoadSelectedTemplate();
        bottom.Controls.Add(cbTpl);

        var bTplCap = Btn("템플릿 캡처", 722, y4 - 2, 110, 28);
        bTplCap.BackColor = Accent; bTplCap.ForeColor = Color.White;
        bTplCap.Click += (s, e) => OpenPicker("template");
        bottom.Controls.Add(bTplCap);

        bottom.Controls.Add(Lbl("허용", 844, y4 + 4, Muted));
        numTplTol = Num(884, y4, 56, 2, 80, 12);
        bottom.Controls.Add(numTplTol);

        lblTpl = Lbl("템플릿: 없음", 956, y4 + 4, Muted);
        bottom.Controls.Add(lblTpl);

        // ---- tab: gather ----
        var gth = new TabPage("  채집  ");
        gth.BackColor = Bg;
        tabs.TabPages.Add(gth);

        gth.Controls.Add(Lbl("이동은 하지 않습니다. 사냥·매크로로 이동하는 동선에 대상이 가까우면 채집합니다.", 16, 64, TextC));

        var bGatherCap = Btn("채집 대상 캡처", 16, 98, 150, 32);
        bGatherCap.BackColor = Accent; bGatherCap.ForeColor = Color.White;
        bGatherCap.Click += (s, e) => OpenPicker("fix:gather");
        gth.Controls.Add(bGatherCap);
        lblGatherTpl = Lbl("템플릿: 없음", 180, 105, Bad);
        gth.Controls.Add(lblGatherTpl);

        gth.Controls.Add(Lbl("채집 키", 16, 148, Muted));
        txtGatherKey = Box("Space", 82, 144, 90); gth.Controls.Add(txtGatherKey);
        gth.Controls.Add(Lbl("(이동은 사냥·매크로가 담당)", 180, 148, Muted));

        gth.Controls.Add(Lbl("채집 거리(px)", 16, 192, Muted));
        numGatherReach = Num(110, 188, 70, 20, 600, 110); gth.Controls.Add(numGatherReach);
        gth.Controls.Add(Lbl("채집 반복", 200, 192, Muted));
        numGatherRepeat = Num(276, 188, 60, 1, 10, 3); gth.Controls.Add(numGatherRepeat);
        gth.Controls.Add(Lbl("채집 후 대기(ms)", 356, 192, Muted));
        numGatherWait = Num(478, 188, 80, 100, 6000, 900); gth.Controls.Add(numGatherWait);

        gth.Controls.Add(Lbl("허용오차", 16, 236, Muted));
        numGatherTol = Num(96, 232, 60, 2, 80, 16); gth.Controls.Add(numGatherTol);

        chkGatherChar = new CheckBox();
        chkGatherChar.Text = "내 캐릭터 인식 사용 (거리 판단)";
        chkGatherChar.Checked = true;
        chkGatherChar.ForeColor = TextC;
        chkGatherChar.AutoSize = true;
        chkGatherChar.Location = new Point(16, 278);
        gth.Controls.Add(chkGatherChar);


        chkGatherPatrol = new CheckBox();
        chkGatherPatrol.Text = "학습 데이터 자동 저장";
        chkGatherPatrol.Checked = false;
        chkGatherPatrol.ForeColor = TextC;
        chkGatherPatrol.AutoSize = true;
        chkGatherPatrol.Location = new Point(16, 306);
        gth.Controls.Add(chkGatherPatrol);

        var bGatherStart = Btn("채집 시작 (F3)", 16, 344, 160, 36);
        bGatherStart.BackColor = Accent; bGatherStart.ForeColor = Color.White;
        bGatherStart.Click += (s, e) => StartGather();
        gth.Controls.Add(bGatherStart);
        var bGatherStop = Btn("정지 (F4)", 186, 344, 120, 36);
        bGatherStop.Click += (s, e) => StopGather();
        gth.Controls.Add(bGatherStop);
        lblGatherState = Lbl("대기", 320, 354, Muted);
        gth.Controls.Add(lblGatherState);

        gth.Controls.Add(Lbl("1. 사냥(F5) 또는 매크로 재생(F9)으로 캐릭터가 이동하는 상태에서 사용하세요.", 16, 402, Muted));
        gth.Controls.Add(Lbl("2. 동선에 광석·약초가 채집 거리 안으로 들어오면 채집 키를 자동으로 누릅니다.", 16, 426, Muted));
        gth.Controls.Add(Lbl("3. 채집에 성공하면 그 화면을 자동 저장합니다 (학습 데이터).", 16, 450, Muted));
        gth.Controls.Add(Lbl("4. 채집 키가 Space가 아니면 게임 설정에 맞게 바꿔주세요.", 16, 474, Muted));

        // ---- tab: map slots (map x 5) ----
        var ms = new TabPage("  맵 슬롯(맵 x 5)  ");
        ms.BackColor = Bg;
        tabs.TabPages.Add(ms);

        ms.Controls.Add(Lbl("맵", 16, 64, Muted));
        cbMap = new ComboBox();
        cbMap.Location = new Point(52, 60);
        cbMap.Width = 320;
        cbMap.DropDownStyle = ComboBoxStyle.DropDown;
        cbMap.BackColor = PanelC; cbMap.ForeColor = TextC; cbMap.FlatStyle = FlatStyle.Flat;
        cbMap.Items.AddRange(new object[] {
            "골렘의 사원3", "사헬지대2", "연구소 C-2 구역", "관계자 외 출입금지", "삐뚫어진 시간",
            "시련의 동굴3", "남겨진 용의 둥지2", "또 다른 망각의 길3", "기사의 전당4", "버려진 발굴지역 4"
        });
        cbMap.SelectedIndex = 0;
        cbMap.SelectedIndexChanged += (s, e) => RefreshSlots();
        cbMap.TextChanged += (s, e) => RefreshSlots();
        ms.Controls.Add(cbMap);

        ms.Controls.Add(Lbl("맵마다 5개 슬롯. F7 녹화는 빈 슬롯에 자동 저장.", 400, 64, Muted));

        for (int i = 0; i < 5; i++)
        {
            int y = 108 + i * 56;
            int idx = i;
            ms.Controls.Add(Lbl((i + 1) + "번", 24, y + 9, TextC));
            var st = Lbl("비어있음", 70, y + 9, Muted);
            slotLbl[i] = st;
            ms.Controls.Add(st);

            var sRec = Btn("녹화", 360, y, 90, 32);
            sRec.Click += (s, e) => StartRecordSlot(idx);
            ms.Controls.Add(sRec);

            var sPlay = Btn("재생", 458, y, 90, 32);
            sPlay.BackColor = Accent; sPlay.ForeColor = Color.White;
            sPlay.Click += (s, e) => StartPlaySlot(idx);
            ms.Controls.Add(sPlay);

            var sDel = Btn("삭제", 556, y, 80, 32);
            sDel.Click += (s, e) => DeleteSlot(idx);
            ms.Controls.Add(sDel);
        }

        ms.Controls.Add(Lbl("반복", 660, 110, Muted));
        cbLoops2 = new ComboBox();
        cbLoops2.DropDownStyle = ComboBoxStyle.DropDownList;
        cbLoops2.Location = new Point(706, 106); cbLoops2.Width = 110;
        cbLoops2.BackColor = PanelC; cbLoops2.ForeColor = TextC; cbLoops2.FlatStyle = FlatStyle.Flat;
        cbLoops2.Items.AddRange(new object[] { "무한", "1회", "5회", "10회", "50회" });
        cbLoops2.SelectedIndex = 0;
        ms.Controls.Add(cbLoops2);

        var bStopAll = Btn("재생 정지 (F10)", 660, 146, 156, 32);
        bStopAll.Click += (s, e) => StopPlay();
        ms.Controls.Add(bStopAll);

        chkSched = new CheckBox();
        chkSched.Text = "랜덤 순환 (지정 간격마다 빈 슬롯 제외 무작위 재생)";
        chkSched.ForeColor = TextC;
        chkSched.AutoSize = true;
        chkSched.Location = new Point(660, 252);
        ms.Controls.Add(chkSched);

        ms.Controls.Add(Lbl("간격(분)", 660, 290, Muted));
        numSchedMin = Num(724, 286, 70, 5, 720, 60);
        ms.Controls.Add(numSchedMin);

        var bSchedOn = Btn("랜덤 순환 시작", 660, 324, 156, 34);
        bSchedOn.BackColor = Accent; bSchedOn.ForeColor = Color.White;
        bSchedOn.Click += (s, e) => StartSched();
        ms.Controls.Add(bSchedOn);

        var bSchedOff = Btn("순환 정지", 824, 324, 100, 34);
        bSchedOff.Click += (s, e) => StopSched();
        ms.Controls.Add(bSchedOff);

        lblSched = Lbl("순환: 꺼짐", 660, 368, Muted);
        ms.Controls.Add(lblSched);
        var bRecStart = Btn("녹화 시작 (F7)", 660, 404, 156, 34);
        bRecStart.BackColor = Bad; bRecStart.ForeColor = Color.White;
        bRecStart.Click += (s, e) => StartAutoRecord();
        ms.Controls.Add(bRecStart);
        var bRecStop = Btn("녹화 정지 (F8)", 824, 404, 140, 34);
        bRecStop.Click += (s, e) => StopRecord();
        ms.Controls.Add(bRecStop);
        var bPlayStart = Btn("재생 시작 (F9)", 660, 444, 156, 34);
        bPlayStart.BackColor = Accent; bPlayStart.ForeColor = Color.White;
        bPlayStart.Click += (s, e) => StartPlaySlot(lastSlotIdx);
        ms.Controls.Add(bPlayStart);
        lblRecState = Lbl("대기", 660, 486, Muted);
        ms.Controls.Add(lblRecState);
        ms.Controls.Add(Lbl("F7 녹화시작 / F8 녹화정지 / F9 재생시작 / F10 재생정지", 660, 512, Muted));

        lblSlotState = Lbl("대기", 660, 190, Muted);
        ms.Controls.Add(lblSlotState);

        ms.Controls.Add(Lbl("녹화: F7 → 입력 → F8 정지 (빈 슬롯에 자동 저장)", 660, 216, Muted));

        ms.Controls.Add(Lbl("사용 순서", 16, 400, TextC));
        ms.Controls.Add(Lbl("1. 맵을 고른다 (맵마다 슬롯 5개가 따로 저장됨)", 16, 428, Muted));
        ms.Controls.Add(Lbl("2. F7 로 녹화 → 게임에서 사냥 동작 → F8 로 정지 (1→5번 빈 슬롯에 자동 저장)", 16, 452, Muted));
        ms.Controls.Add(Lbl("3. [재생] 으로 그 슬롯만 반복, [삭제] 로 지우기", 16, 476, Muted));
        ms.Controls.Add(Lbl("4. 랜덤 순환을 켜면 지정 간격마다 저장된 슬롯을 무작위로 재생", 16, 500, Muted));
        ms.Controls.Add(Lbl("5. 단축키: F7 녹화시작 / F8 녹화정지 / F9 재생시작 / F10 재생정지", 16, 524, Muted));
        // ---- tab: detection ----
        var dt = new TabPage("  인식  ");
        dt.BackColor = Bg;
        tabs.TabPages.Add(dt);
        dt.Controls.Add(Lbl("몹 인식 / 내 캐릭터 인식 / 움직임 인식 설정", 16, 64, TextC));
        dt.Controls.Add(Lbl("몹 템플릿", 16, 104, Muted));
        cbMobTpl = new ComboBox();
        cbMobTpl.Location = new Point(96, 100);
        cbMobTpl.Width = 220;
        cbMobTpl.DropDownStyle = ComboBoxStyle.DropDownList;
        cbMobTpl.BackColor = PanelC; cbMobTpl.ForeColor = TextC; cbMobTpl.FlatStyle = FlatStyle.Flat;
        cbMobTpl.SelectedIndexChanged += (s, e) => LoadSelectedMobTpl();
        dt.Controls.Add(cbMobTpl);
        var bMobCap = Btn("몹 템플릿 캡처", 326, 98, 140, 28);
        bMobCap.BackColor = Accent; bMobCap.ForeColor = Color.White;
        bMobCap.Click += (s, e) => OpenPicker("fix:mobtapl");
        dt.Controls.Add(bMobCap);
        var bCharCap = Btn("내 캐릭터 캡처", 476, 98, 140, 28);
        bCharCap.Click += (s, e) => OpenPicker("fix:char");
        dt.Controls.Add(bCharCap);
        dt.Controls.Add(Lbl("인식 표시", 640, 104, Muted));
        chkShowMob = new CheckBox(); chkShowMob.Text = "몹"; chkShowMob.Checked = true;
        chkShowMob.ForeColor = TextC; chkShowMob.AutoSize = true; chkShowMob.Location = new Point(706, 102);
        dt.Controls.Add(chkShowMob);
        chkShowChar = new CheckBox(); chkShowChar.Text = "내 캐릭터"; chkShowChar.Checked = true;
        chkShowChar.ForeColor = TextC; chkShowChar.AutoSize = true; chkShowChar.Location = new Point(760, 102);
        dt.Controls.Add(chkShowChar);
        chkShowMotion = new CheckBox(); chkShowMotion.Text = "움직임"; chkShowMotion.Checked = true;
        chkShowMotion.ForeColor = TextC; chkShowMotion.AutoSize = true; chkShowMotion.Location = new Point(860, 102);
        dt.Controls.Add(chkShowMotion);
        dt.Controls.Add(Lbl("최대 몹 수", 16, 146, Muted));
        numMobMax = Num(96, 142, 60, 1, 8, 4);
        dt.Controls.Add(numMobMax);
        dt.Controls.Add(Lbl("몹 허용오차", 176, 146, Muted));
        numMobTol = Num(258, 142, 60, 4, 80, 14);
        dt.Controls.Add(numMobTol);
        dt.Controls.Add(Lbl("A/S/D/W 등 이동키는 사냥 탭에서 설정.  여기서는 인식만 담당.", 16, 186, Muted));
        dt.Controls.Add(Lbl("몹 = 빨강, 내 캐릭터 = 초록, 움직임 = 주황 박스로 프리뷰에 표시됩니다.", 16, 210, Muted));
        lblTplStatus = Lbl("템플릿: 몹 0개 / 캐릭터 없음", 16, 244, Bad);
        dt.Controls.Add(lblTplStatus);

        dt.Controls.Add(Lbl("자동 캡처 학습 (선택)", 16, 290, TextC));
        chkLearnUpload = new CheckBox();
        chkLearnUpload.Text = "자동 캡처(룬/거탐 패널)를 서버로 보내 개선에 참여 (익명)";
        chkLearnUpload.ForeColor = TextC;
        chkLearnUpload.AutoSize = true;
        chkLearnUpload.Location = new Point(16, 318);
        chkLearnUpload.CheckedChanged += (s, e) => { learnEnabled = chkLearnUpload.Checked; SaveLearnSettings(); UpdateLearnLabel(); };
        dt.Controls.Add(chkLearnUpload);

        dt.Controls.Add(Lbl("전송 설정", 16, 350, Muted));
        lblLearnCfg = Lbl("설정 없음", 84, 350, Bad);
        dt.Controls.Add(lblLearnCfg);

        var bLearnTest = Btn("전송 테스트", 16, 378, 120, 30);
        bLearnTest.Click += (s, e) => TestLearnUpload();
        dt.Controls.Add(bLearnTest);
        lblLearnState = Lbl("대기", 150, 386, Muted);
        dt.Controls.Add(lblLearnState);

        dt.Controls.Add(Lbl("패널 영역만 전송합니다 (닉네임·채팅·인벤토리 제외). 끄면 아무것도 보내지 않습니다.", 16, 420, Muted));
        dt.Controls.Add(Lbl("서버 주소/키는 설치 폴더의 supabase.txt 에 넣습니다 (사용법.txt 참고).", 16, 442, Muted));
        // ---- tab: rune / captcha ----
        var rp = new TabPage("  룬/거탐  ");
        rp.BackColor = Bg;
        tabs.TabPages.Add(rp);
        rp.Controls.Add(Lbl("룬 자동 해제 / 거탐 자동 해제 (메이플어스 화면 기준)", 16, 14, TextC));
        rp.Controls.Add(Lbl("1) 패널 감지 템플릿", 16, 52, Muted));
        var bRunePanel = Btn("룬 패널 캡처", 16, 76, 130, 30);
        bRunePanel.Click += (s, e) => OpenPicker("fix:rune_panel");
        rp.Controls.Add(bRunePanel);
        var bCapPanel = Btn("거탐 패널 캡처", 154, 76, 130, 30);
        bCapPanel.Click += (s, e) => OpenPicker("fix:captcha_panel");
        rp.Controls.Add(bCapPanel);
        lblRuneTpl = Lbl("룬 패널: 없음 / 거탐 패널: 없음", 296, 82, Muted);
        rp.Controls.Add(lblRuneTpl);
        rp.Controls.Add(Lbl("2) 룬 화살표 4종 캡처", 16, 122, Muted));
        var bUp = Btn("↑ 위", 16, 146, 76, 30);
        bUp.Click += (s, e) => OpenPicker("fix:arrow_up");
        rp.Controls.Add(bUp);
        var bDown = Btn("↓ 아래", 98, 146, 76, 30);
        bDown.Click += (s, e) => OpenPicker("fix:arrow_down");
        rp.Controls.Add(bDown);
        var bLeft = Btn("← 왼", 180, 146, 76, 30);
        bLeft.Click += (s, e) => OpenPicker("fix:arrow_left");
        rp.Controls.Add(bLeft);
        var bRight = Btn("→ 오", 262, 146, 76, 30);
        bRight.Click += (s, e) => OpenPicker("fix:arrow_right");
        rp.Controls.Add(bRight);
        lblArrowTpl = Lbl("화살표: 0/4 캡처됨", 348, 152, Muted);
        rp.Controls.Add(lblArrowTpl);
        rp.Controls.Add(Lbl("3) 키 / 영역", 16, 192, Muted));
        rp.Controls.Add(Lbl("룬 확인키", 16, 220, Muted));
        txtRuneConfirm = Box("Enter", 92, 216, 90);
        rp.Controls.Add(txtRuneConfirm);
        rp.Controls.Add(Lbl("거탐 글자 영역", 200, 220, Muted));
        var bCapRegion = Btn("영역 지정", 300, 214, 100, 28);
        bCapRegion.Click += (s, e) => OpenPicker("captcharegion");
        rp.Controls.Add(bCapRegion);
        rp.Controls.Add(Lbl("OCR", 412, 220, Muted));
        txtOcrLang = Box("ko-KR", 448, 216, 80);
        rp.Controls.Add(txtOcrLang);
        rp.Controls.Add(Lbl("허용오차", 16, 256, Muted));
        numRuneTol = Num(84, 252, 56, 4, 80, 16);
        rp.Controls.Add(numRuneTol);
        rp.Controls.Add(Lbl("거탐 대기(ms)", 156, 256, Muted));
        numCapWait = Num(252, 252, 70, 500, 10000, 2000);
        rp.Controls.Add(numCapWait);

        rp.Controls.Add(Lbl("거탐 마우스 클릭", 16, 292, Muted));
        var bCapFocus = Btn("입력 전 클릭", 122, 286, 110, 28);
        bCapFocus.Click += (s, e) => OpenPicker("capfocus");
        rp.Controls.Add(bCapFocus);
        var bCapConfirm = Btn("확인 버튼 클릭", 240, 286, 120, 28);
        bCapConfirm.Click += (s, e) => OpenPicker("capconfirm");
        rp.Controls.Add(bCapConfirm);
        lblCapClick = Lbl("클릭: 없음 (Enter 사용)", 368, 292, Muted);
        rp.Controls.Add(lblCapClick);
        var bCapClickTest = Btn("지점 테스트", 560, 286, 100, 28);
        bCapClickTest.Click += (s, e) =>
        {
            if (capConfirmRect.IsEmpty) { Log("확인 클릭 지점을 먼저 지정하세요"); return; }
            if (!FindGame()) { Log("msw 없음"); return; }
            Log("클릭 테스트 - 3초 후 확인 지점을 클릭합니다 (게임 창을 앞에 두세요)");
            var th = new Thread(() => { Thread.Sleep(3000); ClickNormalized(capConfirmRect); });
            th.IsBackground = true;
            th.Start();
        };
        rp.Controls.Add(bCapClickTest);

        chkMouseRestore = new CheckBox();
        chkMouseRestore.Text = "클릭 후 마우스 원위치";
        chkMouseRestore.Checked = true;
        chkMouseRestore.ForeColor = TextC;
        chkMouseRestore.AutoSize = true;
        chkMouseRestore.Location = new Point(680, 292);
        rp.Controls.Add(chkMouseRestore);
        chkAutoSolve = new CheckBox();
        chkAutoSolve.Text = "사냥 중에도 룬/거탐 자동 해제";
        chkAutoSolve.Checked = true;
        chkAutoSolve.ForeColor = TextC;
        chkAutoSolve.AutoSize = true;
        chkAutoSolve.Location = new Point(420, 330);
        rp.Controls.Add(chkAutoSolve);
        var bSolve = Btn("자동 해제 시작 (F11)", 16, 326, 180, 34);
        bSolve.BackColor = Accent; bSolve.ForeColor = Color.White;
        bSolve.Click += (s, e) => StartSolve();
        rp.Controls.Add(bSolve);
        var bSolveStop = Btn("정지", 204, 326, 90, 34);
        bSolveStop.Click += (s, e) => StopSolve();
        rp.Controls.Add(bSolveStop);
        lblSolve = Lbl("대기", 306, 334, Muted);
        rp.Controls.Add(lblSolve);
        rp.Controls.Add(Lbl("사용법: 각 버튼 누르고 화면에서 정확히 드래그 → 자동 저장.", 16, 372, Muted));
        rp.Controls.Add(Lbl("룬: 패널 + 화살표 4개를 한 번만 캡처하면 순서를 읽어 자동 입력.", 16, 394, Muted));
        rp.Controls.Add(Lbl("거탐: 패널 + 글자 영역 캡처 → OCR 로 읽어 입력 후 확인키.", 16, 416, Muted));

        rp.Controls.Add(Lbl("4) 룬까지 이동해서 해제 (선택)", 16, 452, TextC));
        var bRuneObj = Btn("룬 오브젝트 캡처", 16, 478, 150, 30);
        bRuneObj.BackColor = Accent; bRuneObj.ForeColor = Color.White;
        bRuneObj.Click += (s, e) => OpenPicker("fix:rune_obj");
        rp.Controls.Add(bRuneObj);
        lblRuneObj = Lbl("룬 오브젝트: 없음", 178, 485, Bad);
        rp.Controls.Add(lblRuneObj);

        rp.Controls.Add(Lbl("상호작용 키", 16, 522, Muted));
        txtRuneInteract = Box("Space", 104, 518, 90); rp.Controls.Add(txtRuneInteract);
        rp.Controls.Add(Lbl("접근 거리(px)", 210, 522, Muted));
        numRuneReach = Num(310, 518, 70, 20, 600, 110); rp.Controls.Add(numRuneReach);
        rp.Controls.Add(Lbl("이동 시간(ms)", 396, 522, Muted));
        numRuneMove = Num(500, 518, 70, 40, 1000, 170); rp.Controls.Add(numRuneMove);

        chkRuneWalk = new CheckBox();
        chkRuneWalk.Text = "룬이 보이면 그쪽으로 이동해서 해제";
        chkRuneWalk.Checked = true;
        chkRuneWalk.ForeColor = TextC;
        chkRuneWalk.AutoSize = true;
        rp.Controls.Add(Lbl("이동", 16, 560, Muted));
        txtGatherLeft = Box("Left", 56, 556, 80); rp.Controls.Add(txtGatherLeft);
        txtGatherRight = Box("Right", 144, 556, 80); rp.Controls.Add(txtGatherRight);

        chkRuneWalk.Location = new Point(16, 596);
        rp.Controls.Add(chkRuneWalk);

        chkRuneReturn = new CheckBox();
        chkRuneReturn.Text = "해제 후 원위치로 복귀";
        chkRuneReturn.Checked = true;
        chkRuneReturn.ForeColor = TextC;
        chkRuneReturn.AutoSize = true;
        chkRuneReturn.Location = new Point(300, 596);
        rp.Controls.Add(chkRuneReturn);

        rp.Controls.Add(Lbl("룬 오브젝트를 캡처하면: 이동 → 상호작용 키 → 화살표 패널 자동 해제 → 반대 방향으로 복귀.", 16, 632, Muted));
        rp.Controls.Add(Lbl("이동 키는 룬 이동에 사용됩니다 (기본 Left/Right).", 16, 654, Muted));
        // 로그 탭은 제거 (헤더 [로그] 버튼이 로그 파일을 연다)

        // 탭 페이지가 내용보다 작게 생성되면 자동 스크롤되어 상단이 잘린다 → 스크롤 위치를 0으로 되돌리고 끈다
        foreach (TabPage tp in tabs.TabPages)
        {
            tp.AutoScroll = true;
            tp.AutoScrollPosition = new Point(0, 0);
            tp.AutoScroll = false;
        }

        // 탭 페이지 z-순서 초기화 (마지막 탭이 가려지는 문제 방지)
        try
        {
            tabs.SelectedIndex = tabs.TabPages.Count - 1;
            Application.DoEvents();
            tabs.SelectedIndex = 0;
            Application.DoEvents();
        }
        catch { }

        LoadMacros();
        LoadTemplates();
        ReloadRuneTemplates();
        ReloadCharTpl();
        LoadGatherTpl();
        LoadLearnSettings();
        LoadMobTplList();
        CheckUpdate(true);
        RefreshSlots();
        LoadVision();
    }

    static void Log(string s)
    {
        string line = DateTime.Now.ToString("HH:mm:ss") + "  " + s;
        try
        {
            string p = Path.Combine(AppDir, "mapleus.log");
            var fi = new FileInfo(p);
            if (fi.Exists && fi.Length > 512 * 1024) File.Delete(p);
            File.AppendAllText(p, line + "\r\n");
        }
        catch { }
        if (logBox == null) return;
        if (logBox.TextLength > 12000) logBox.Text = "";
        logBox.AppendText(line + "\r\n");
    }

    // ------------------------------------------------ instant hotkey (LL hook) --
    static IntPtr hkHook = IntPtr.Zero;
    static HookProc hkHookProc;
    static bool hkF3, hkF4, hkF5, hkF6, hkF7, hkF8, hkF9, hkF10, hkF11, hkF12;

    static void InstallHotkeyHook()
    {
        if (hkHook != IntPtr.Zero) return;
        hkHookProc = HotkeyCallback;
        hkHook = SetWindowsHookEx(13, hkHookProc, GetModuleHandle(null), 0);
        if (hkHook == IntPtr.Zero) Log("단축키 훅 실패: " + Marshal.GetLastWin32Error());
    }

    static IntPtr HotkeyCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = wParam.ToInt32();
            if (msg == 0x100 || msg == 0x104)
            {
                var k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
                bool injected = (k.flags & 0x10) != 0;
                if (!injected)
                {
                    switch (k.vkCode)
                    {
                        case 0x72: hkF3 = true; break;
                        case 0x73: hkF4 = true; break;
                        case 0x74: hkF5 = true; break;
                        case 0x75: hkF6 = true; break;
                        case 0x76: hkF7 = true; break;
                        case 0x77: hkF8 = true; break;
                        case 0x78: hkF9 = true; break;
                        case 0x79: hkF10 = true; break;
                        case 0x7A: hkF11 = true; break;
                        case 0x7B: hkF12 = true; break;
                    }
                }
            }
        }
        return CallNextHookEx(hkHook, nCode, wParam, lParam);
    }

    // true once per physical press, no matter how short the tap was
    static bool Hit(ref bool flag, int vk)
    {
        if (flag) { flag = false; return true; }
        return (GetAsyncKeyState(vk) & 0x8001) != 0;
    }

    static void Hotkeys()
    {
        if (Hit(ref hkF3, 0x72)) { if (!gathering) StartGather(); }          // F3 채집 시작
        if (Hit(ref hkF4, 0x73)) { if (gathering) StopGather(); }            // F4 채집 정지
        if (Hit(ref hkF5, 0x74)) { if (!hunting) StartHunt(); }              // F5 사냥 시작
        if (Hit(ref hkF6, 0x75)) { if (hunting) StopHunt(); }                // F6 사냥 정지
        if (Hit(ref hkF7, 0x76)) { if (!recording) StartAutoRecord(); }      // F7 녹화 시작
        if (Hit(ref hkF8, 0x77)) { if (recording) StopRecord(); }            // F8 녹화 정지
        if (Hit(ref hkF9, 0x78)) { if (!playing) StartPlaySlot(lastSlotIdx); } // F9 재생 시작
        if (Hit(ref hkF10, 0x79)) { if (playing) StopPlay(); }               // F10 재생 정지
        if (Hit(ref hkF11, 0x7A)) { if (!solving) StartSolve(); }            // F11
        if (Hit(ref hkF12, 0x7B)) { if (solving) StopSolve(); }              // F12
    }

    static void StopAll()
    {
        if (hunting) StopHunt();
        if (recording) StopRecord();
        if (playing) StopPlay();
    }

    static int Vk(string s)
    {
        s = (s ?? "").Trim();
        if (s.Length == 0) return 0;
        var k = Keys.None;
        try { k = (Keys)Enum.Parse(typeof(Keys), s, true); } catch { }
        if (k != Keys.None) return (int)k;
        var m = System.Text.RegularExpressions.Regex.Match(s, @"^(?:0x)?([0-9A-Fa-f]{1,2})$");
        if (m.Success) { int v; if (int.TryParse(m.Groups[1].Value, System.Globalization.NumberStyles.HexNumber, null, out v)) return v; }
        return 0;
    }

    static void Tap(int vk)
    {
        if (vk == 0) return;
        ScanKey(vk, true);
        Thread.Sleep(25);
        ScanKey(vk, false);
    }

    // ------------------------------------------------------------- capture --
    static bool FindGame()
    {
        foreach (var p in Process.GetProcessesByName("msw"))
        {
            if (p.MainWindowHandle != IntPtr.Zero) { gameHwnd = p.MainWindowHandle; return true; }
        }
        gameHwnd = IntPtr.Zero;
        return false;
    }

    static Bitmap Capture()
    {
        if (gameHwnd == IntPtr.Zero) return null;
        RECT r;
        if (!GetClientRect(gameHwnd, out r)) return null;
        POINT pt; pt.X = 0; pt.Y = 0;
        if (!ClientToScreen(gameHwnd, ref pt)) return null;
        int w = r.R - r.L, h = r.B - r.T;
        if (w <= 0 || h <= 0) return null;
        var bmp = new Bitmap(w, h, PixelFormat.Format24bppRgb);
        bool ok = false;
        try
        {
            using (var g = Graphics.FromImage(bmp))
            {
                IntPtr dc = g.GetHdc();
                ok = PrintWindow(gameHwnd, dc, 2);
                g.ReleaseHdc(dc);
            }
        }
        catch { ok = false; }
        if (ok && !MostlyBlack(bmp)) return bmp;
        if (GetForegroundWindow() != gameHwnd) return bmp;
        try
        {
            using (var g = Graphics.FromImage(bmp))
                g.CopyFromScreen(pt.X, pt.Y, 0, 0, new Size(w, h), CopyPixelOperation.SourceCopy);
        }
        catch { }
        return (chkCrop != null && chkCrop.Checked) ? CropBlack(bmp) : bmp;
    }

    static Bitmap CropBlack(Bitmap src)
    {
        int w = src.Width, h = src.Height;
        int minX = w, minY = h, maxX = -1, maxY = -1;
        var bd = src.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                for (int y = 0; y < h; y += 2)
                {
                    byte* row = p + y * bd.Stride;
                    for (int x = 0; x < w; x += 2)
                    {
                        int b = row[x * 3], g = row[x * 3 + 1], r = row[x * 3 + 2];
                        if (r + g + b > 30)
                        {
                            if (x < minX) minX = x;
                            if (x > maxX) maxX = x;
                            if (y < minY) minY = y;
                            if (y > maxY) maxY = y;
                        }
                    }
                }
            }
        }
        finally { src.UnlockBits(bd); }
        if (maxX <= minX + 10 || maxY <= minY + 10) return src;
        var rect = new Rectangle(minX, minY, maxX - minX + 1, maxY - minY + 1);
        if (rect.Width * rect.Height > w * h * 0.95) return src;
        try { var c = src.Clone(rect, PixelFormat.Format24bppRgb); src.Dispose(); return c; }
        catch { return src; }
    }

    static int Brightness(Bitmap b)
    {
        int step = Math.Max(16, b.Width / 20);
        long sum = 0; int n = 0;
        for (int y = 0; y < b.Height; y += step)
            for (int x = 0; x < b.Width; x += step) { var c = b.GetPixel(x, y); sum += c.R + c.G + c.B; n++; }
        return n == 0 ? 0 : (int)(sum / (3.0 * n));
    }

    static bool MostlyBlack(Bitmap b)
    {
        int step = Math.Max(8, b.Width / 40);
        long sum = 0; int n = 0;
        for (int y = 0; y < b.Height; y += step)
            for (int x = 0; x < b.Width; x += step) { var c = b.GetPixel(x, y); sum += c.R + c.G + c.B; n++; }
        return n == 0 || (sum / (double)n) < 12.0;
    }

    static void Tick()
    {
        bool found = FindGame();
        lblGame.Text = found ? ("대상: msw " + (GetForegroundWindow() == gameHwnd ? "(앞)" : "(뒤)")) : "대상: msw 없음";
        lblGame.ForeColor = found ? (GetForegroundWindow() == gameHwnd ? Good : Muted) : Bad;
        if (!found) return;

        var bmp = Capture();
        if (bmp == null) return;
        // MapleStory Worlds stops rendering when unfocused and PrintWindow then
        // returns black; keep the last good frame instead of a black one.
        if (MostlyBlack(bmp) && lastFrame != null) { bmp.Dispose(); return; }
        if (lastFrame != null) lastFrame.Dispose();
        lastFrame = bmp;
        preview.Image = null;
        preview.Invalidate();

        if (!hpRect.IsEmpty)
        {
            int hp = MeasureHp(bmp, Scale(hpRect, bmp.Width, bmp.Height));
            lblHp.Text = "HP: " + hp + "%";
            lblHp.ForeColor = hp < (int)numHpMin.Value ? Bad : Good;
        }
        if (!targetRect.IsEmpty && targetColor != Color.Empty)
        {
            var c = AverageColor(bmp, Scale(targetRect, bmp.Width, bmp.Height));
            double d = Dist(c, targetColor);
            lblTarget.Text = string.Format("대상 거리 {0:N0} / 허용 {1}", d, (int)numColorTol.Value);
            lblTarget.ForeColor = d <= (int)numColorTol.Value ? Good : Muted;

        if (template != null)
        {
            int mx, my;
            lastTplScore = MatchTemplate(bmp, template, out mx, out my);
            lastTplPos = new Point(mx, my);
            bool hit = lastTplScore <= (double)numTplTol.Value;
            if (lblTpl != null)
            {
                lblTpl.Text = "template " + templateName + ": " + lastTplScore.ToString("N1") + "  (tol " + ((int)numTplTol.Value) + ")";
                lblTpl.ForeColor = hit ? Good : Muted;
            }
        }

        if (tplMob != null && chkShowMob != null && chkShowMob.Checked)
            FindMobs(bmp, tplMob, (double)numMobTol.Value, (int)numMobMax.Value);
        else { mobBoxes.Clear(); mobScores.Clear(); }

        if (chkShowChar != null && chkShowChar.Checked) FindChar(bmp);
        else charBox = Rectangle.Empty;

        if (chkShowMotion != null && chkShowMotion.Checked) FindMotion(bmp);
        else motionBoxes.Clear();
        }
    }

    static Rectangle Scale(Rectangle n, int w, int h)
    {
        return new Rectangle((int)(n.X * w / 10000.0), (int)(n.Y * h / 10000.0),
            Math.Max(1, (int)(n.Width * w / 10000.0)), Math.Max(1, (int)(n.Height * h / 10000.0)));
    }

    static int MeasureHp(Bitmap bmp, Rectangle r)
    {
        r.Intersect(new Rectangle(0, 0, bmp.Width, bmp.Height));
        if (r.Width <= 0 || r.Height <= 0) return -1;
        int red = 0, total = 0;
        var bd = bmp.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                for (int y = 0; y < r.Height; y++)
                {
                    byte* row = p + y * bd.Stride;
                    for (int x = 0; x < r.Width; x++)
                    {
                        byte b = row[x * 3], g = row[x * 3 + 1], rr = row[x * 3 + 2];
                        total++;
                        if (rr > 90 && rr > g * 1.4 && rr > b * 1.4) red++;
                    }
                }
            }
        }
        finally { bmp.UnlockBits(bd); }
        return total == 0 ? -1 : (int)(100.0 * red / total);
    }

    static Color AverageColor(Bitmap bmp, Rectangle r)
    {
        r.Intersect(new Rectangle(0, 0, bmp.Width, bmp.Height));
        if (r.Width <= 0 || r.Height <= 0) return Color.Empty;
        long rr = 0, gg = 0, bb = 0, n = 0;
        var bd = bmp.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                for (int y = 0; y < r.Height; y += 2)
                {
                    byte* row = p + y * bd.Stride;
                    for (int x = 0; x < r.Width; x += 2)
                    { bb += row[x * 3]; gg += row[x * 3 + 1]; rr += row[x * 3 + 2]; n++; }
                }
            }
        }
        finally { bmp.UnlockBits(bd); }
        return n == 0 ? Color.Empty : Color.FromArgb((int)(rr / n), (int)(gg / n), (int)(bb / n));
    }

    static double Dist(Color a, Color b)
    {
        return Math.Sqrt(Math.Pow(a.R - b.R, 2) + Math.Pow(a.G - b.G, 2) + Math.Pow(a.B - b.B, 2)) / 3.0;
    }

    static void LearnColor()
    {
        if (targetRect.IsEmpty || lastFrame == null) { Log("대상 영역 먼저 지정"); return; }
        targetColor = AverageColor(lastFrame, Scale(targetRect, lastFrame.Width, lastFrame.Height));
        Log("대상 색 학습 RGB(" + targetColor.R + "," + targetColor.G + "," + targetColor.B + ")");
        SaveVision();
    }

    // ------------------------------------------------------- region picker --
    static void OpenPicker(string mode)
    {
        Bitmap img = lastFrame != null ? new Bitmap(lastFrame) : Capture();
        if (img == null || MostlyBlack(img))
        {
            Log("게임 화면 캡처 실패 - 메이플어스 창을 한 번 앞에 두면 캡처됩니다");
            if (img != null) img.Dispose();
            return;
        }
        string title = (mode == "hp" ? "HP 바" : "대상(몬스터)") + " 영역 지정";
        var f = new Form();
        f.Text = title + "  -  드래그해서 지정, ESC 취소";
        f.WindowState = FormWindowState.Maximized;
        f.BackColor = Color.Black;
        f.KeyPreview = true;

        var bar = new Panel();
        bar.Dock = DockStyle.Top; bar.Height = 44; bar.BackColor = PanelC;
        f.Controls.Add(bar);

        var info = new Label();
        info.Text = "마우스로 정확히 드래그하세요.  (휠 = 확대/축소는 버튼)";
        info.ForeColor = TextC;
        info.Location = new Point(12, 12); info.AutoSize = true;
        bar.Controls.Add(info);

        var coords = new Label();
        coords.ForeColor = Muted;
        coords.Location = new Point(420, 12); coords.AutoSize = true;
        bar.Controls.Add(coords);

        var btnFit = new Button();
        btnFit.Text = "화면맞춤"; btnFit.Location = new Point(700, 8); btnFit.Size = new Size(90, 28);
        btnFit.FlatStyle = FlatStyle.Flat; btnFit.BackColor = Panel2; btnFit.ForeColor = TextC;
        bar.Controls.Add(btnFit);
        var btn100 = new Button();
        btn100.Text = "100%"; btn100.Location = new Point(796, 8); btn100.Size = new Size(70, 28);
        btn100.FlatStyle = FlatStyle.Flat; btn100.BackColor = Panel2; btn100.ForeColor = TextC;
        bar.Controls.Add(btn100);
        var btn200 = new Button();
        btn200.Text = "200%"; btn200.Location = new Point(872, 8); btn200.Size = new Size(70, 28);
        btn200.FlatStyle = FlatStyle.Flat; btn200.BackColor = Panel2; btn200.ForeColor = TextC;
        bar.Controls.Add(btn200);
        var btnOk = new Button();
        btnOk.Text = "확인"; btnOk.Location = new Point(950, 8); btnOk.Size = new Size(80, 28);
        btnOk.FlatStyle = FlatStyle.Flat; btnOk.BackColor = Accent; btnOk.ForeColor = Color.White;
        bar.Controls.Add(btnOk);
        var btnCancel = new Button();
        btnCancel.Text = "취소"; btnCancel.Location = new Point(1036, 8); btnCancel.Size = new Size(80, 28);
        btnCancel.FlatStyle = FlatStyle.Flat; btnCancel.BackColor = Panel2; btnCancel.ForeColor = TextC;
        bar.Controls.Add(btnCancel);

        var host = new Panel();
        host.Dock = DockStyle.Fill;
        host.AutoScroll = true;
        host.BackColor = Color.Black;
        f.Controls.Add(host);

        var pic = new PictureBox();
        pic.SizeMode = PictureBoxSizeMode.StretchImage;
        pic.Image = img;
        pic.BackColor = Color.Black;
        host.Controls.Add(pic);

        double zoom = 1.0;
        Action layout = () =>
        {
            int w = (int)(img.Width * zoom), h = (int)(img.Height * zoom);
            pic.Size = new Size(w, h);
            pic.Location = new Point(0, 0);
        };

        Action fit = () =>
        {
            double sx = (host.ClientSize.Width - 20) / (double)img.Width;
            double sy = (host.ClientSize.Height - 20) / (double)img.Height;
            zoom = Math.Max(0.1, Math.Min(sx, sy));
            layout();
        };
        f.Shown += (s, e) => fit();
        host.Resize += (s, e) => { if (Math.Abs(zoom - Math.Round(zoom, 3)) >= 0 && pic.Width <= 0) fit(); };
        btnFit.Click += (s, e) => fit();
        btn100.Click += (s, e) => { zoom = 1.0; layout(); };
        btn200.Click += (s, e) => { zoom = 2.0; layout(); };

        Point down = Point.Empty;
        Rectangle sel = Rectangle.Empty;
        bool dragging = false;

        pic.MouseDown += (s, e) => { dragging = true; down = e.Location; sel = Rectangle.Empty; };
        pic.MouseMove += (s, e) =>
        {
            int ix = (int)(e.X / zoom), iy = (int)(e.Y / zoom);
            if (ix >= 0 && iy >= 0 && ix < img.Width && iy < img.Height)
                coords.Text = string.Format("x={0} y={1}  RGB{2}", ix, iy, img.GetPixel(ix, iy));
            if (dragging) { sel = RectOf(down, e.Location); pic.Invalidate(); }
        };
        pic.MouseUp += (s, e) =>
        {
            dragging = false;
            sel = RectOf(down, e.Location);
            pic.Invalidate();
        };
        pic.Paint += (s, e) =>
        {
            if (sel.Width > 2 && sel.Height > 2)
            {
                using (var pen = new Pen(mode == "hp" ? Color.Lime : Color.Orange, 2))
                    e.Graphics.DrawRectangle(pen, sel);
                using (var b = new SolidBrush(Color.FromArgb(60, mode == "hp" ? Color.Lime : Color.Orange)))
                    e.Graphics.FillRectangle(b, sel);
            }
        };

        btnOk.Click += (s, e) =>
        {
            if (sel.Width < 3 || sel.Height < 3) { info.Text = "영역이 너무 작습니다 - 다시 드래그"; return; }
            int x = (int)(sel.X / zoom), y = (int)(sel.Y / zoom);
            int w = (int)(sel.Width / zoom), h = (int)(sel.Height / zoom);
            var norm = new Rectangle((int)(x * 10000.0 / img.Width), (int)(y * 10000.0 / img.Height),
                Math.Max(1, (int)(w * 10000.0 / img.Width)), Math.Max(1, (int)(h * 10000.0 / img.Height)));
            if (mode.StartsWith("fix:"))
            {
                SaveTplAs(img, new Rectangle(x, y, w, h), mode.Substring(4));
            }
            else if (mode == "captcharegion")
            {
                capRegion = norm;
                SaveVision();
                Log("거탐 글자 영역 지정");
            }
            else if (mode == "capfocus" || mode == "capconfirm")
            {
                if (mode == "capfocus") capFocusRect = norm; else capConfirmRect = norm;
                SaveVision();
                UpdateCapLabels();
                Log(mode == "capfocus" ? "거탐 입력 전 클릭 지점 지정" : "거탐 확인 클릭 지점 지정");
            }
            else if (mode == "template")
            {
                SaveTemplateFrom(img, new Rectangle(x, y, w, h));
            }
            else
            {
                if (mode == "hp") hpRect = norm; else targetRect = norm;
                SaveVision();
            }
            Log(title + " 지정: " + w + "x" + h + "px (" + x + "," + y + ")");
            f.Close();
        };
        btnCancel.Click += (s, e) => f.Close();
        f.KeyDown += (s, e) => { if (e.KeyCode == Keys.Escape) f.Close(); };
        f.FormClosed += (s, e) => { pic.Image = null; img.Dispose(); };

        f.Show();
    }

    static Rectangle RectOf(Point a, Point b)
    {
        return new Rectangle(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Abs(a.X - b.X), Math.Abs(a.Y - b.Y));
    }
    // ---------------------------------------------------------- drag select --
    static Point dragStart; static bool dragging;
    static void PreviewDown(object s, MouseEventArgs e) { dragging = true; dragStart = e.Location; }
    static void PreviewUp(object s, MouseEventArgs e)
    {
        if (!dragging) { return; }
        dragging = false;
        if (drawMode == "") return;
        var r = Normalize(dragStart, e.Location);
        var norm = ToNorm(r);
        if (drawMode == "hp") hpRect = norm; else targetRect = norm;
        Log(drawMode + " 영역 지정 완료");
        drawMode = "";
        SaveVision();
        preview.Invalidate();
    }
    static Rectangle Normalize(Point a, Point b) { return new Rectangle(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Abs(a.X - b.X), Math.Abs(a.Y - b.Y)); }
    static Rectangle ToNorm(Rectangle px)
    {
        if (lastFrame == null) return Rectangle.Empty;
        var box = ZoomBox(lastFrame.Width, lastFrame.Height);
        return new Rectangle((int)((px.X - box.X) * 10000.0 / box.Width), (int)((px.Y - box.Y) * 10000.0 / box.Height),
            Math.Max(1, (int)(px.Width * 10000.0 / box.Width)), Math.Max(1, (int)(px.Height * 10000.0 / box.Height)));
    }
    static Rectangle ZoomBox(int iw, int ih)
    {
        double s = Math.Min(preview.ClientSize.Width / (double)iw, preview.ClientSize.Height / (double)ih);
        int w = (int)(iw * s), h = (int)(ih * s);
        return new Rectangle((preview.ClientSize.Width - w) / 2, (preview.ClientSize.Height - h) / 2, w, h);
    }
    static void PreviewPaint(object s, PaintEventArgs e)
    {
        if (lastFrame == null) return;
        var box = ZoomBox(lastFrame.Width, lastFrame.Height);
        e.Graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
        e.Graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        e.Graphics.SmoothingMode = SmoothingMode.HighQuality;
        e.Graphics.CompositingQuality = CompositingQuality.HighQuality;
        e.Graphics.DrawImage(lastFrame, box);
        Draw(e.Graphics, box, hpRect, Color.Lime);
        Draw(e.Graphics, box, targetRect, Color.Orange);

        double dsc = Math.Min(box.Width / (double)lastFrame.Width, box.Height / (double)lastFrame.Height);
        foreach (var mb in motionBoxes)
        {
            var rr = new Rectangle(box.X + (int)(mb.X * dsc), box.Y + (int)(mb.Y * dsc), (int)(mb.Width * dsc), (int)(mb.Height * dsc));
            using (var pen = new Pen(Color.Orange, 1)) e.Graphics.DrawRectangle(pen, rr);
        }
        for (int mi2 = 0; mi2 < mobBoxes.Count; mi2++)
        {
            var mb = mobBoxes[mi2];
            var rr = new Rectangle(box.X + (int)(mb.X * dsc), box.Y + (int)(mb.Y * dsc), (int)(mb.Width * dsc), (int)(mb.Height * dsc));
            using (var pen = new Pen(Color.Red, 2)) e.Graphics.DrawRectangle(pen, rr);
            e.Graphics.DrawString("Mob " + mobScores[mi2].ToString("N1"), form.Font, Brushes.Red, rr.X, rr.Y - 14);
        }
        if (!charBox.IsEmpty)
        {
            var rr = new Rectangle(box.X + (int)(charBox.X * dsc), box.Y + (int)(charBox.Y * dsc), (int)(charBox.Width * dsc), (int)(charBox.Height * dsc));
            using (var pen = new Pen(Color.Lime, 2)) e.Graphics.DrawRectangle(pen, rr);
            e.Graphics.DrawString("ME " + charScore.ToString("N1"), form.Font, Brushes.Lime, rr.X, rr.Y - 14);
        }
        if (dragging) e.Graphics.DrawRectangle(Pens.White, Normalize(dragStart, preview.PointToClient(Cursor.Position)));

        if (template != null && lastTplPos.X >= 0 && lastTplScore <= (double)numTplTol.Value)
        {
            var rr = new Rectangle(box.X + (int)(lastTplPos.X * dsc), box.Y + (int)(lastTplPos.Y * dsc),
                (int)(template.Width * dsc), (int)(template.Height * dsc));
            using (var pen = new Pen(Color.Cyan, 2)) e.Graphics.DrawRectangle(pen, rr);
        }
    }
    static void Draw(Graphics g, Rectangle box, Rectangle norm, Color c)
    {
        if (norm.IsEmpty) return;
        using (var p = new Pen(c, 2))
            g.DrawRectangle(p, box.X + (int)(norm.X * box.Width / 10000.0), box.Y + (int)(norm.Y * box.Height / 10000.0),
                (int)(norm.Width * box.Width / 10000.0), (int)(norm.Height * box.Height / 10000.0));
    }

    // ---------------------------------------------------------- big preview --
    static Form bigForm;
    static PictureBox bigPic;

    static void ToggleBig()
    {
        if (bigForm != null && !bigForm.IsDisposed) { bigForm.Close(); bigForm = null; return; }
        bigForm = new Form();
        bigForm.Text = "메이플어스 확대  (ESC 닫기)";
        bigForm.WindowState = FormWindowState.Maximized;
        bigForm.BackColor = Color.Black;
        bigForm.KeyPreview = true;
        bigForm.KeyDown += (s, e) => { if (e.KeyCode == Keys.Escape) bigForm.Close(); };

        bigPic = new PictureBox();
        bigPic.Dock = DockStyle.Fill;
        bigPic.SizeMode = PictureBoxSizeMode.Normal;
        bigPic.BackColor = Color.Black;
        bigForm.Controls.Add(bigPic);
        bigPic.Paint += (bs, be) => {
            if (lastFrame == null) return;
            double sx = bigPic.ClientSize.Width / (double)lastFrame.Width;
            double sy = bigPic.ClientSize.Height / (double)lastFrame.Height;
            double ss = Math.Min(sx, sy);
            int dw = (int)(lastFrame.Width * ss), dh = (int)(lastFrame.Height * ss);
            var dr = new Rectangle((bigPic.ClientSize.Width - dw) / 2, (bigPic.ClientSize.Height - dh) / 2, dw, dh);
            be.Graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            be.Graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
            be.Graphics.DrawImage(lastFrame, dr);
        };

        var t = new System.Windows.Forms.Timer();
        t.Interval = 200;
        t.Tick += (s, e) =>
        {
            if (lastFrame == null) return;
            var old = bigPic.Image;
            bigPic.Invalidate();
            if (old != null) old.Dispose();
        };
        t.Start();
        bigForm.FormClosed += (s, e) => { t.Stop(); t.Dispose(); bigForm = null; };
        bigForm.Show();
    }
    // ----------------------------------------------------------- hunt loop ---
    static void StartHunt()
    {
        if (hunting) return;
        if (!FindGame()) { Log("msw 없음"); return; }
        if (hpRect.IsEmpty && targetRect.IsEmpty) { Log("영역 먼저 지정"); return; }
        hunting = true;
        lblState.Text = "사냥 중"; lblState.ForeColor = Good;
        Log("사냥 시작 (F10 정지)");
        huntThread = new Thread(HuntLoop); huntThread.IsBackground = true; huntThread.Start();
    }

    static void StopHunt()
    {
        if (!hunting) return;
        hunting = false;
        lblState.Text = "정지"; lblState.ForeColor = Bad;
        Log("사냥 정지");
    }

    static void HuntLoop()
    {
        int vkL = Vk(txtLeft.Text), vkR = Vk(txtRight.Text), vkA = Vk(txtAttack.Text),
            vkJ = Vk(txtJump.Text), vkP = Vk(txtPotion.Text);
        var rnd = new Random();
        bool right = true; int stuck = 0;

        while (hunting)
        {
            if (solvingNow) { Thread.Sleep(200); continue; }
            if (GetForegroundWindow() != gameHwnd) { Thread.Sleep(300); continue; }
            var bmp = Capture();
            if (bmp == null) { Thread.Sleep(200); continue; }

            int hp = hpRect.IsEmpty ? -1 : MeasureHp(bmp, Scale(hpRect, bmp.Width, bmp.Height));
            bool haveTarget = false;
            if (template != null)
            {
                int tmx, tmy;
                double tsc = MatchTemplate(bmp, template, out tmx, out tmy);
                haveTarget = tsc <= (double)numTplTol.Value;
            }
            else if (!targetRect.IsEmpty && targetColor != Color.Empty)
            {
                var c = AverageColor(bmp, Scale(targetRect, bmp.Width, bmp.Height));
                haveTarget = Dist(c, targetColor) <= (int)numColorTol.Value;
            }
            bmp.Dispose();
                solvingNow = false;

            if (chkPotion.Checked && hp >= 0 && hp < (int)numHpMin.Value) { Tap(vkP); Thread.Sleep(200); }

            if (haveTarget || !chkOnlyOnTarget.Checked)
            {
                for (int i = 0; i < (int)numAttack.Value && hunting; i++) { Tap(vkA); Thread.Sleep(120); }
                stuck = 0;
            }
            else
            {
                stuck++;
                int dir = right ? vkR : vkL;
                if (dir != 0)
                {
                    int ms = Math.Max(60, (int)numWalk.Value + rnd.Next(-(int)numJitter.Value, (int)numJitter.Value + 1));
                    keybd_event((byte)dir, 0, 0, UIntPtr.Zero);
                    int w = 0; while (w < ms && hunting) { Thread.Sleep(20); w += 20; }
                    keybd_event((byte)dir, 0, 2, UIntPtr.Zero);
                }
                if (stuck > 12 && vkJ != 0) { Tap(vkJ); stuck = 0; }
                right = !right;
            }
            if ((int)numPause.Value > 0) Thread.Sleep((int)numPause.Value);
        }
    }

    // ------------------------------------------------------------- recorder --
    static void StartRecord()
    {
        if (recording) return;
        if (playing) StopPlay();
        events.Clear();
        recWatch.Reset(); recWatch.Start();
        if (recSlot >= 0) recTarget = SlotPath(recSlot);
        recording = true;
        lblRecState.Text = "녹화 중... F7 또는 정지 버튼";
        lblRecState.ForeColor = Bad;
        Log("녹화 시작");
        if (hook == IntPtr.Zero)
        {
            hookProc = HookCallback;
            hook = SetWindowsHookEx(13, hookProc, GetModuleHandle(null), 0);
            if (hook == IntPtr.Zero) Log("후킹 실패: " + Marshal.GetLastWin32Error());
        }
    }

    static void StopRecord()
    {
        if (!recording) return;
        recording = false;
        recWatch.Stop();
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
        lblRecState.Text = "대기 (" + events.Count + "개 입력)";
        lblRecState.ForeColor = Muted;
        if (events.Count >= 2)
        {
            string target = recTarget != null ? recTarget : Path.Combine(MacroDir, "rec_" + DateTime.Now.ToString("MMdd_HHmmss") + ".txt");
            Directory.CreateDirectory(Path.GetDirectoryName(target));
            SaveMacro(target);
            string name = Path.GetFileName(target);
            Log("저장: " + name + " (" + events.Count + " events)");
            recTarget = null; recSlot = -1;
            RefreshSlots();
            LoadMacros();
        }
        else Log("녹화된 입력이 없음");
    }

    static IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0 && recording)
        {
            var k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
            if (k.vkCode >= 0x72 && k.vkCode <= 0x7B) return CallNextHookEx(hook, nCode, wParam, lParam);
            bool injected = (k.flags & 0x10) != 0;
            if (!injected)
            {
                int msg = wParam.ToInt32();
                bool down = (msg == 0x100 || msg == 0x104);
                bool up = (msg == 0x101 || msg == 0x105);
                if (down || up)
                {
                    var e = new Rec();
                    e.vk = (int)k.vkCode;
                    e.down = down;
                    e.ms = (int)recWatch.ElapsedMilliseconds;
                    lock (events) events.Add(e);
                }
            }
        }
        return CallNextHookEx(hook, nCode, wParam, lParam);
    }

    static string MacroDir
    {
        get
        {
            string d = Path.Combine(AppDir, "macros");
            if (!Directory.Exists(d)) Directory.CreateDirectory(d);
            return d;
        }
    }

    static void SaveMacro(string path)
    {
        var sb = new StringBuilder();
        sb.AppendLine("# mapleus macro v1");
        lock (events) foreach (var e in events) sb.AppendLine(e.vk + "|" + (e.down ? 1 : 0) + "|" + e.ms);
        File.WriteAllText(path, sb.ToString());
    }

    static void LoadMacros()
    {
        if (lstMacros == null) return;
        lstMacros.Items.Clear();
        try
        {
            foreach (var f in Directory.GetFiles(MacroDir, "*.txt")) lstMacros.Items.Add(Path.GetFileName(f));
        }
        catch { }
    }

    static void DeleteMacro()
    {
        if (lstMacros.SelectedItem == null) return;
        try
        {
            File.Delete(Path.Combine(MacroDir, lstMacros.SelectedItem.ToString()));
            Log("삭제: " + lstMacros.SelectedItem);
            LoadMacros();
        }
        catch { }
    }

    static void StartPlay()
    {
        if (playing || lstMacros.SelectedItem == null) { if (lstMacros.SelectedItem == null) Log("선택된 매크로 없음"); return; }
        string path = Path.Combine(MacroDir, lstMacros.SelectedItem.ToString());
        var recs = new List<Rec>();
        foreach (var line in File.ReadAllLines(path))
        {
            if (line.StartsWith("#")) continue;
            var p = line.Split('|');
            if (p.Length != 3) continue;
            var e = new Rec();
            e.vk = int.Parse(p[0]); e.down = p[1] == "1"; e.ms = int.Parse(p[2]);
            recs.Add(e);
        }
        if (recs.Count == 0) { Log("빈 매크로"); return; }

        int loops = 0;
        if (cbLoops.SelectedItem != null)
        {
            string s = cbLoops.SelectedItem.ToString();
            if (s != "무한") loops = int.Parse(s.Replace("회", ""));
        }

        playing = true;
        lblRecState.Text = "재생 중"; lblRecState.ForeColor = Good;
        Log("재생: " + lstMacros.SelectedItem + " (" + (loops == 0 ? "무한" : loops + "회") + ")");
        playThread = new Thread(() => PlayLoop(recs, loops)); playThread.IsBackground = true; playThread.Start();
    }

    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint mapType);

    static bool IsExtKey(int vk)
    {
        switch (vk)
        {
            case 0x21: case 0x22: case 0x23: case 0x24: case 0x25:
            case 0x26: case 0x27: case 0x28: case 0x2C: case 0x2D:
            case 0x2E: case 0x6F: case 0x90: case 0xA3: case 0xA5:
                return true;
        }
        return false;
    }

    static void ScanKey(int vk, bool down)
    {
        var inp = new INPUT();
        inp.type = 1;
        inp.ki.wVk = (ushort)vk;
        inp.ki.wScan = (ushort)MapVirtualKey((uint)vk, 0);
        uint f = IsExtKey(vk) ? 0x0001u : 0u;          // KEYEVENTF_EXTENDEDKEY for arrows etc.
        if (!down) f |= 0x0002u;                        // KEYEVENTF_KEYUP
        inp.ki.dwFlags = f;
        SendInput(1, new INPUT[] { inp }, Marshal.SizeOf(typeof(INPUT)));
    }

    static void WaitGameForeground()
    {
        int waited = 0;
        while (playing && GetForegroundWindow() != gameHwnd)
        {
            if (gameHwnd == IntPtr.Zero) FindGame();
            Thread.Sleep(150);
            waited += 150;
            if (waited % 3000 == 0) Log("재생 대기: 게임 창을 한 번 클릭하면 입력이 시작됩니다");
            if (waited > 60000) { Log("재생 대기 시간 초과 - 정지"); playing = false; return; }
        }
    }

    static void PlayLoop(List<Rec> recs, int loops)
    {
        int done = 0;
        while (playing && (loops == 0 || done < loops))
        {
            int prev = 0;
            foreach (var e in recs)
            {
                if (!playing) return;
                int wait = e.ms - prev;
                prev = e.ms;
                while (wait > 0)
                {
                    if (!playing) return;
                    int step = Math.Min(100, wait);
                    Thread.Sleep(step);
                    wait -= step;
                    // only send into the game window
                    WaitGameForeground();
                }
                ScanKey(e.vk, e.down);
            }
            done++;
            if (loops == 0) Thread.Sleep(250);   // small gap between loops
        }
        playing = false;
    }

    static void StopPlay()
    {
        if (!playing) return;
        playing = false;
        lblRecState.Text = "대기"; lblRecState.ForeColor = Muted;
        if (lblSlotState != null) { lblSlotState.Text = "대기"; lblSlotState.ForeColor = Muted; }
        Log("재생 정지");
    }

    // ---------------------------------------------------------------- gather --
    static void LoadGatherTpl()
    {
        if (tplGather != null) { tplGather.Dispose(); tplGather = null; }
        tplGather = LoadTpl("gather");
        if (lblGatherTpl != null)
        {
            lblGatherTpl.Text = tplGather != null
                ? "템플릿: O (" + tplGather.Width + "x" + tplGather.Height + ")"
                : "템플릿: 없음 - 먼저 캡처";
            lblGatherTpl.ForeColor = tplGather != null ? Good : Bad;
        }
    }

    static void SetGatherState(string s)
    {
        if (lblGatherState == null) return;
        try { lblGatherState.BeginInvoke((Action)delegate { lblGatherState.Text = s; }); } catch { }
    }

    static void StartGather()
    {
        if (gathering) return;
        if (!FindGame()) { Log("msw 없음"); return; }
        if (tplGather == null) LoadGatherTpl();
        if (tplGather == null) { Log("채집 대상 템플릿이 없습니다 - 먼저 캡처"); return; }
        gathering = true;
        if (lblGatherState != null) { lblGatherState.Text = "탐색 중"; lblGatherState.ForeColor = Good; }
        Log("채집 시작 (F4 정지) - 대상: " + tplGather.Width + "x" + tplGather.Height);
        gatherThread = new Thread(GatherLoop); gatherThread.IsBackground = true; gatherThread.Start();
    }

    static void StopGather()
    {
        if (!gathering) return;
        gathering = false;
        if (lblGatherState != null) { lblGatherState.Text = "대기"; lblGatherState.ForeColor = Muted; }
        Log("채집 정지");
    }

    static void GatherLoop()
    {
        int vkKey = Vk(txtGatherKey.Text);
        if (vkKey == 0) vkKey = 0x20;
        int reach = (int)numGatherReach.Value;
        int repeat = (int)numGatherRepeat.Value;
        int waitMs = (int)numGatherWait.Value;
        double tol = (double)numGatherTol.Value;
        bool learn = chkGatherPatrol != null && chkGatherPatrol.Checked;
        while (gathering)
        {
            if (solvingNow) { Thread.Sleep(150); continue; }
            if (GetForegroundWindow() != gameHwnd) { SetGatherState("게임 창 대기"); Thread.Sleep(300); continue; }
            var bmp = Capture();
            if (bmp == null) { Thread.Sleep(250); continue; }
            int nx = 0, ny = 0;
            double score = MatchTemplate(bmp, tplGather, out nx, out ny);
            bool found = score <= tol;
            if (!found)
            {
                SetGatherState("동선 대기");
                bmp.Dispose();
                Thread.Sleep(250);
                continue;
            }
            int meX = bmp.Width / 2;
            if (chkGatherChar != null && chkGatherChar.Checked && tplChar != null)
            {
                int mx, my;
                double cs = MatchTemplate(bmp, tplChar, out mx, out my);
                if (cs <= (double)numTplTol.Value) meX = mx + tplChar.Width / 2;
            }
            int nodeX = nx + tplGather.Width / 2;
            if (Math.Abs(nodeX - meX) > reach)
            {
                SetGatherState("대상 있음 (거리 밖)");
                bmp.Dispose();
                Thread.Sleep(250);
                continue;
            }
            SetGatherState("채집 중 (" + score.ToString("N1") + ")");
            for (int i = 0; i < repeat && gathering; i++)
            {
                ScanKey(vkKey, true);
                Thread.Sleep(70);
                ScanKey(vkKey, false);
                Thread.Sleep(140);
            }
            Thread.Sleep(waitMs);
            // 성공 판정: 같은 대상이 사라졌으면 그 화면을 학습 데이터로 저장
            var after = Capture();
            if (after != null)
            {
                int ax, ay;
                double s2 = MatchTemplate(after, tplGather, out ax, out ay);
                after.Dispose();
                if (s2 > tol)
                {
                    Log("채집 성공");
                    if (learn) AutoSavePanel(bmp, tplGather, nx, ny, "gather");
                }
            }
            bmp.Dispose();
            Thread.Sleep(300);
        }
    }

    // ---------------------------------------------------------- random sched --
    static void StartSched()
    {
        if (schedOn) { Log("랜덤 순환: 이미 켜져 있음"); return; }
        schedOn = true;
        if (lblSched != null) { lblSched.Text = "순환: 켜짐"; lblSched.ForeColor = Good; }
        Log("랜덤 순환 시작: " + (int)numSchedMin.Value + "분마다 랜덤 슬롯 재생 (" + MapName() + ")");
        if (schedTimer == null)
        {
            schedTimer = new System.Windows.Forms.Timer();
            schedTimer.Interval = 1000;
            schedTimer.Tick += (s, e) => SchedTick();
        }
        schedLeft = (int)numSchedMin.Value * 60;
        schedTimer.Start();
    }
    static void StopSched()
    {
        if (!schedOn) return;
        schedOn = false;
        if (schedTimer != null) schedTimer.Stop();
        if (lblSched != null) { lblSched.Text = "순환: 꺼짐"; lblSched.ForeColor = Muted; }
        Log("랜덤 순환 정지");
    }
    static int schedLeft;
    static void SchedTick()
    {
        if (!schedOn) return;
        schedLeft--;
        if (lblSched != null)
            lblSched.Text = "순환: 켜짐  다음까지 " + (schedLeft / 60) + "분 " + (schedLeft % 60) + "초";
        if (schedLeft > 0) return;
        schedLeft = (int)numSchedMin.Value * 60;
        PlayRandomSlot();
    }
    static void PlayRandomSlot()
    {
        var list = new System.Collections.Generic.List<int>();
        for (int i = 0; i < 5; i++)
            if (File.Exists(SlotPath(i))) list.Add(i);
        if (list.Count == 0)
        {
            Log("랜덤 순환: " + MapName() + " 에 저장된 슬롯이 없음");
            return;
        }
        int pick = list[new Random(Guid.NewGuid().GetHashCode()).Next(list.Count)];
        Log("랜덤 순환: " + MapName() + " / " + (pick + 1) + "번 슬롯 재생");
        StartPlaySlot(pick);
    }
    // ------------------------------------------------------------ map slots --
    static string MapName()
    {
        string s = cbMap == null ? "" : (cbMap.Text ?? "").Trim();
        if (s.Length == 0) s = "기본맵";
        foreach (char c in Path.GetInvalidFileNameChars()) s = s.Replace(c, '_');
        return s;
    }

    static string SlotPath(int slot)
    {
        return Path.Combine(MacroDir, MapName(), "slot" + (slot + 1) + ".txt");
    }

    static void RefreshSlots()
    {
        if (slotLbl == null) return;
        for (int i = 0; i < 5; i++)
        {
            string p = SlotPath(i);
            if (File.Exists(p))
            {
                int n = 0;
                try { foreach (var l in File.ReadAllLines(p)) if (!l.StartsWith("#")) n++; } catch { }
                slotLbl[i].Text = "저장됨  (" + n + " 입력)";
                slotLbl[i].ForeColor = Good;
            }
            else { slotLbl[i].Text = "비어있음"; slotLbl[i].ForeColor = Muted; }
        }
    }

    // ------------------------------------------------------ auto slot filling --
    static bool AnyFreeSlot()
    {
        for (int i = 0; i < 5; i++) if (!File.Exists(SlotPath(i))) return true;
        return false;
    }

    static int AutoSlotIndex()
    {
        for (int i = 0; i < 5; i++) if (!File.Exists(SlotPath(i))) return i;
        int oldest = 0; DateTime t = DateTime.MaxValue;
        for (int i = 0; i < 5; i++)
        {
            var fi = new FileInfo(SlotPath(i));
            if (!fi.Exists) return i;
            if (fi.LastWriteTime < t) { t = fi.LastWriteTime; oldest = i; }
        }
        return oldest;
    }

    static void StartAutoRecord()
    {
        if (recording) return;
        int slot = AutoSlotIndex();
        if (!AnyFreeSlot())
            Log("슬롯 5개가 모두 참 → 가장 오래된 " + (slot + 1) + "번을 덮어씁니다");
        StartRecordSlot(slot);
    }

    static void StartRecordSlot(int slot)
    {
        lastSlotIdx = slot;
        recSlot = slot;
        recTarget = SlotPath(slot);
        Directory.CreateDirectory(Path.GetDirectoryName(recTarget));
        Log("녹화 시작: " + MapName() + " / " + (slot + 1) + "번 (자동 배정)");
        StartRecord();
        if (lblRecState != null) { lblRecState.Text = "녹화 중 → " + (slot + 1) + "번 슬롯"; lblRecState.ForeColor = Bad; }
        RefreshSlots();
    }

    static void StartPlaySlot(int slot)
    {
        lastSlotIdx = slot;
        string p = SlotPath(slot);
        if (!File.Exists(p)) { Log((slot + 1) + "번 슬롯이 비어있음 - 먼저 녹화"); return; }
        int loops = 0;
        string sel = cbLoops2 != null && cbLoops2.SelectedItem != null ? cbLoops2.SelectedItem.ToString() : "무한";
        if (sel != "무한") loops = int.Parse(sel.Replace("회", ""));
        Log("슬롯 재생: " + MapName() + " / " + (slot + 1) + "번");
        PlayFile(p, loops);
    }

    static void DeleteSlot(int slot)
    {
        string p = SlotPath(slot);
        try { if (File.Exists(p)) File.Delete(p); } catch { }
        Log((slot + 1) + "번 슬롯 삭제");
        RefreshSlots();
    }

    static void PlayFile(string path, int loops)
    {
        var recs = new List<Rec>();
        foreach (var line in File.ReadAllLines(path))
        {
            if (line.StartsWith("#") || line.Trim().Length == 0) continue;
            var p = line.Split('|');
            if (p.Length != 3) continue;
            var e = new Rec();
            e.vk = int.Parse(p[0]); e.down = p[1] == "1"; e.ms = int.Parse(p[2]);
            recs.Add(e);
        }
        if (recs.Count == 0) { Log("빈 매크로"); return; }
        if (playing) StopPlay();
        // if the user pressed the button while the tool was focused, hand focus to the game
        if (gameHwnd == IntPtr.Zero) FindGame();
        if (gameHwnd != IntPtr.Zero && GetForegroundWindow() != gameHwnd)
            SetForegroundWindow(gameHwnd);
        playing = true;
        lblSlotState.Text = "재생 중"; lblSlotState.ForeColor = Good;
        playThread = new Thread(() => PlayLoop(recs, loops));
        playThread.IsBackground = true;
        playThread.Start();
    }
    // -------------------------------------------------------------- template --
    static string TplDir
    {
        get
        {
            string d = Path.Combine(AppDir, "templates");
            if (!Directory.Exists(d)) Directory.CreateDirectory(d);
            return d;
        }
    }

    static void LoadTemplates()
    {
        if (cbTpl == null) return;
        string keep = templateName;
        cbTpl.Items.Clear();
        foreach (var f in Directory.GetFiles(TplDir, "*.bmp")) cbTpl.Items.Add(Path.GetFileNameWithoutExtension(f));
        if (keep != null && cbTpl.Items.Contains(keep)) cbTpl.SelectedItem = keep;
        else if (cbTpl.Items.Count > 0) cbTpl.SelectedIndex = 0;
    }

    static void LoadSelectedTemplate()
    {
        if (cbTpl == null || cbTpl.SelectedItem == null) { template = null; templateName = ""; return; }
        string name = cbTpl.SelectedItem.ToString();
        string p = Path.Combine(TplDir, name + ".bmp");
        try
        {
            if (template != null) template.Dispose();
            template = new Bitmap(p);
            templateName = name;
            if (lblTpl != null) lblTpl.Text = "템플릿: " + name + " (" + template.Width + "x" + template.Height + ")";
        }
        catch { template = null; }
    }

    static void SaveTplAs(Bitmap src, Rectangle r, string name)
    {
        try
        {
            r.Intersect(new Rectangle(0, 0, src.Width, src.Height));
            if (r.Width < 4 || r.Height < 4) { Log("영역이 너무 작음 - 다시 드래그"); return; }
            string path = Path.Combine(TplDir, name + ".bmp");
            using (var crop = src.Clone(r, PixelFormat.Format24bppRgb)) crop.Save(path, ImageFormat.Bmp);
            Log("저장: " + name + ".bmp (" + r.Width + "x" + r.Height + ")");
            ReloadRuneTemplates();
            if (name == "mobtapl") LoadMobTplList();
            if (name == "char") ReloadCharTpl();
            if (name == "gather") LoadGatherTpl();
        }
        catch (Exception ex) { Log("저장 실패: " + ex.Message); }
    }

    static void SaveTemplateFrom(Bitmap src, Rectangle r)
    {
        try
        {
            r.Intersect(new Rectangle(0, 0, src.Width, src.Height));
            if (r.Width < 6 || r.Height < 6) { Log("템플릿이 너무 작음"); return; }
            string name = "tpl_" + DateTime.Now.ToString("HHmmss");
            string path = Path.Combine(TplDir, name + ".bmp");
            using (var crop = src.Clone(r, PixelFormat.Format24bppRgb))
            {
                crop.Save(path, ImageFormat.Bmp);
            }
            Log("template saved: " + name + ".bmp (" + r.Width + "x" + r.Height + ")");
            LoadTemplates();
            if (cbTpl.Items.Contains(name)) cbTpl.SelectedItem = name;
        }
        catch (Exception ex) { Log("템플릿 저장 실패: " + ex.Message); }
    }

    static byte[] GrayOf(Bitmap b)
    {
        var g = new byte[b.Width * b.Height];
        var bd = b.LockBits(new Rectangle(0, 0, b.Width, b.Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                for (int y = 0; y < b.Height; y++)
                {
                    byte* row = p + y * bd.Stride;
                    for (int x = 0; x < b.Width; x++)
                    {
                        byte bl = row[x * 3], gr = row[x * 3 + 1], rd = row[x * 3 + 2];
                        g[y * b.Width + x] = (byte)((rd * 30 + gr * 59 + bl * 11) / 100);
                    }
                }
            }
        }
        finally { b.UnlockBits(bd); }
        return g;
    }

    // coarse-to-fine grayscale SAD. returns mean absolute difference (lower = better)
    static double MatchTemplate(Bitmap frame, Bitmap tpl, out int bx, out int by)
    {
        bx = -1; by = -1;
        if (frame == null || tpl == null) return 999;
        int tw = tpl.Width, th = tpl.Height;
        if (frame.Width < tw + 2 || frame.Height < th + 2) return 999;
        byte[] tg = GrayOf(tpl);

        double best = 999;
        var bd = frame.LockBits(new Rectangle(0, 0, frame.Width, frame.Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                int sx = Math.Max(4, tw / 8), sy = Math.Max(4, th / 8);   // sampling step

                // coarse pass
                for (int y = 0; y <= frame.Height - th; y += sx)
                {
                    byte* row = p + y * bd.Stride;
                    for (int x = 0; x <= frame.Width - tw; x += sx)
                    {
                        long sum = 0; int n = 0;
                        for (int ty = 0; ty < th; ty += sy)
                        {
                            byte* frow = row + ty * bd.Stride;
                            int trow = ty * tw;
                            for (int tx = 0; tx < tw; tx += sx)
                            {
                                byte bl = frow[(x + tx) * 3], gr = frow[(x + tx) * 3 + 1], rd = frow[(x + tx) * 3 + 2];
                                int gray = (rd * 30 + gr * 59 + bl * 11) / 100;
                                int d = gray - tg[trow + tx];
                                sum += d < 0 ? -d : d; n++;
                            }
                        }
                        double sc = sum / (double)n;
                        if (sc < best) { best = sc; bx = x; by = y; }
                    }
                }

                // fine pass around the coarse hit
                if (bx >= 0)
                {
                    int x0 = Math.Max(0, bx - sx), x1 = Math.Min(frame.Width - tw, bx + sx);
                    int y0 = Math.Max(0, by - sy), y1 = Math.Min(frame.Height - th, by + sy);
                    for (int y = y0; y <= y1; y++)
                    {
                        byte* row = p + y * bd.Stride;
                        for (int x = x0; x <= x1; x++)
                        {
                            long sum = 0; int n = 0;
                            for (int ty = 0; ty < th; ty += 2)
                            {
                                byte* frow = row + ty * bd.Stride;
                                int trow = ty * tw;
                                for (int tx = 0; tx < tw; tx += 2)
                                {
                                    byte bl = frow[(x + tx) * 3], gr = frow[(x + tx) * 3 + 1], rd = frow[(x + tx) * 3 + 2];
                                    int gray = (rd * 30 + gr * 59 + bl * 11) / 100;
                                    int d = gray - tg[trow + tx];
                                    sum += d < 0 ? -d : d; n++;
                                }
                            }
                            double sc = sum / (double)n;
                            if (sc < best) { best = sc; bx = x; by = y; }
                        }
                    }
                }
            }
        }
        finally { frame.UnlockBits(bd); }
        return best;
    }
    // ------------------------------------------------------------- updater --
    const string AppVersion = "1.2.27";
    // 피드는 GitHub(클라우드)에 있으므로 판매자 PC가 꺼져 있어도 고객은 언제든 패치된다.
    // GitHub API(캐시 없음) → raw → jsDelivr → githack 순서로 시도한다.
    const string GhApiBase = "https://api.github.com/repos/dododo13579123-dot/maple-dist/contents/release/";
    static readonly string[] FeedBases = new string[] {
        "https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/",
        "https://cdn.jsdelivr.net/gh/dododo13579123-dot/maple-dist@main/release/",
        "https://raw.githack.com/dododo13579123-dot/maple-dist/main/release/"
    };

    static string GetFeedJson(System.Net.WebClient wc)
    {
        // 1) GitHub API: CDN 캐시가 없어 방금 올린 버전도 즉시 보인다
        try
        {
            string meta = wc.DownloadString(GhApiBase + "MapleusTool.json?ref=main&t=" + DateTime.Now.Ticks);
            var c = System.Text.RegularExpressions.Regex.Match(meta, "\"content\"\\s*:\\s*\"([^\"]+)\"");
            if (c.Success)
            {
                string b64 = c.Groups[1].Value.Replace("\\n", "").Replace("\n", "");
                string json = System.Text.Encoding.UTF8.GetString(Convert.FromBase64String(b64));
                if (json.Contains("\"version\"")) return json;
            }
        }
        catch { }
        // 2) 미러들
        foreach (var b in FeedBases)
        {
            for (int attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    string json = wc.DownloadString(b + "MapleusTool.json?t=" + DateTime.Now.Ticks);
                    if (json.Contains("\"version\"")) return json;
                }
                catch { Thread.Sleep(400); }
            }
        }
        return null;
    }

    static bool DownloadFileTo(System.Net.WebClient wc, string name, string tmp, string want)
    {
        // 1) GitHub API raw (캐시 없음)
        try
        {
            var req = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(GhApiBase + name + "?ref=main&t=" + DateTime.Now.Ticks);
            req.UserAgent = "MapleusTool";
            req.Accept = "application/vnd.github.raw";
            req.Timeout = 30000;
            req.KeepAlive = false;
            using (var resp = (System.Net.HttpWebResponse)req.GetResponse())
            using (var fs = File.Create(tmp))
                resp.GetResponseStream().CopyTo(fs);
            if (want == null || Sha256Of(tmp) == want) return true;
        }
        catch { }
        // 2) 미러들
        foreach (var b in FeedBases)
        {
            try
            {
                if (File.Exists(tmp)) File.Delete(tmp);
                wc.DownloadFile(b + name + "?t=" + DateTime.Now.Ticks, tmp);
                if (want == null || Sha256Of(tmp) == want) return true;
            }
            catch { Thread.Sleep(400); }
        }
        return false;
    }

    static void CheckUpdate(bool silent)
    {
        Thread t = new Thread(() =>
        {
            try
            {
                System.Net.ServicePointManager.SecurityProtocol = (System.Net.SecurityProtocolType)3072;
                string json = null;
                using (var wc = new System.Net.WebClient())
                {
                    wc.Headers.Add("User-Agent", "MapleusTool");
                    json = GetFeedJson(wc);
                    if (json == null) { Log("업데이트: 피드에 연결하지 못했습니다 (인터넷 확인)"); return; }
                    var m = System.Text.RegularExpressions.Regex.Match(json, "\"version\"\\s*:\\s*\"([^\"]+)\"");
                    if (!m.Success) { Log("업데이트: 피드를 읽지 못했습니다"); return; }
                    string feedVer = m.Groups[1].Value;
                    if (CompareVer(feedVer, AppVersion) <= 0)
                    {
                        if (!silent) Log("업데이트: 최신입니다 (" + AppVersion + ")");
                        return;
                    }
                    var em = System.Text.RegularExpressions.Regex.Match(json,
                        "\"path\"\\s*:\\s*\"MapleusTool\\.exe\"[^}]*?\"sha256\"\\s*:\\s*\"([0-9a-fA-F]{64})\"");
                    if (!em.Success)
                        em = System.Text.RegularExpressions.Regex.Match(json,
                            "\"sha256\"\\s*:\\s*\"([0-9a-fA-F]{64})\"[^}]*?\"path\"\\s*:\\s*\"MapleusTool\\.exe\"");
                    string want = em.Success ? em.Groups[1].Value.ToLower() : null;
                    Log("업데이트 발견: " + AppVersion + " -> " + feedVer + "  다운로드 중...");

                    // 추가 파일(예: ocr.ps1)도 매니페스트에 있으면 함께 갱신
                    foreach (System.Text.RegularExpressions.Match x in System.Text.RegularExpressions.Regex.Matches(json,
                        "\"path\"\\s*:\\s*\"([^\"]+)\"[^}]*?\"sha256\"\\s*:\\s*\"([0-9a-fA-F]{64})\""))
                    {
                        string rel = x.Groups[1].Value;
                        if (rel.Equals("MapleusTool.exe", StringComparison.OrdinalIgnoreCase)) continue;
                        if (!System.Text.RegularExpressions.Regex.IsMatch(rel, "^[A-Za-z0-9._-]+$")) continue;
                        string dest = Path.Combine(AppDir, rel);
                        string t2 = dest + ".new";
                        if (DownloadFileTo(wc, rel, t2, x.Groups[2].Value.ToLower()))
                        {
                            try
                            {
                                File.Copy(t2, dest, true);
                                File.Delete(t2);
                                Log("업데이트: " + rel + " 갱신");
                            }
                            catch (Exception ex) { Log("업데이트: " + rel + " 적용 실패 " + ex.Message); }
                        }
                        else Log("업데이트: " + rel + " 받기 실패 (건너뜀)");
                    }

                    string tmp = Path.Combine(Path.GetTempPath(), "mapleus_new.exe");
                    if (!DownloadFileTo(wc, "MapleusTool.exe", tmp, want))
                    {
                        Log("업데이트 취소: 다운로드/검증 실패");
                        try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                        return;
                    }
                    string self = Application.ExecutablePath;
                    string old = self + ".old";
                    try { if (File.Exists(old)) File.Delete(old); } catch { }
                    try { File.Move(self, old); } catch { }
                    try
                    {
                        File.Copy(tmp, self, true);
                        File.Delete(tmp);
                        Log("업데이트 적용: 재시작합니다");
                        Process.Start(new ProcessStartInfo(self) { WorkingDirectory = AppDir, UseShellExecute = true });
                        Application.Exit();
                    }
                    catch (Exception ex)
                    {
                        Log("업데이트 실패: " + ex.Message);
                        try { if (!File.Exists(self)) File.Move(old, self); } catch { }
                    }
                }
            }
            catch (Exception ex) { Log("업데이트 오류: " + ex.Message); }
        });
        t.IsBackground = true;
        t.Start();
    }
    static string Sha256Of(string path)
    {
        using (var sha = System.Security.Cryptography.SHA256.Create())
        using (var fs = File.OpenRead(path))
            return BitConverter.ToString(sha.ComputeHash(fs)).Replace("-", "").ToLower();
    }
    static int CompareVer(string a, string b)
    {
        string[] pa = a.Split('.'), pb = b.Split('.');
        for (int i = 0; i < 3; i++)
        {
            int x = 0, y = 0;
            if (i < pa.Length) int.TryParse(pa[i], out x);
            if (i < pb.Length) int.TryParse(pb[i], out y);
            if (x != y) return x.CompareTo(y);
        }
        return 0;
    }
    // --------------------------------------------------- profile backup ------
    static readonly string[] ProfileDirs = new string[] { "macros", "templates", "glyphs" };
    static readonly string[] ProfileFiles = new string[] { "vision.json", "supabase.txt" };

    static void ExportProfile()
    {
        try
        {
            string name = "MapleusProfile_" + DateTime.Now.ToString("yyyyMMdd_HHmm") + ".zip";
            string dest = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), name);
            if (!ExportProfileTo(dest)) return;
            Log("설정 내보내기 완료: " + dest);
            try { Process.Start("explorer.exe", "/select,\"" + dest + "\""); } catch { }
        }
        catch (Exception ex) { Log("내보내기 실패: " + ex.Message); }
    }

    static bool ExportProfileTo(string dest)
    {
        using (var zip = System.IO.Compression.ZipFile.Open(dest, System.IO.Compression.ZipArchiveMode.Create))
        {
            foreach (var f in ProfileFiles)
            {
                string p = Path.Combine(AppDir, f);
                if (!File.Exists(p)) continue;
                var entry = zip.CreateEntry(f, System.IO.Compression.CompressionLevel.Optimal);
                using (var es = entry.Open())
                using (var fs = File.OpenRead(p)) fs.CopyTo(es);
            }
            foreach (var d in ProfileDirs)
            {
                string root = Path.Combine(AppDir, d);
                if (!Directory.Exists(root)) continue;
                foreach (var f in Directory.GetFiles(root, "*", SearchOption.AllDirectories))
                {
                    string rel = f.Substring(AppDir.Length).TrimStart('\\');
                    try
                    {
                        var entry = zip.CreateEntry(rel, System.IO.Compression.CompressionLevel.Optimal);
                        using (var es = entry.Open())
                        using (var fs = File.OpenRead(f)) fs.CopyTo(es);
                    }
                    catch { }
                }
            }
        }
        return true;
    }

    // ------------------------------------------------- cloud profile sync -----
    const string ProfileCode = "default";

    static void UploadProfileCloud()
    {
        Thread t = new Thread(() =>
        {
            try
            {
                var cfg = LoadSupCfg();
                if (cfg == null) { Log("설정 공유: supabase.txt 없음"); return; }
                string tmp = Path.Combine(Path.GetTempPath(), "mapleus_profile.zip");
                ExportProfileTo(tmp);
                string remote = "profiles/" + ProfileCode + "_" + DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".zip";
                string url = cfg[0] + "/storage/v1/object/" + cfg[2] + "/" + remote;
                System.Net.ServicePointManager.SecurityProtocol = (System.Net.SecurityProtocolType)3072;
                var req = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
                req.Method = "POST";
                req.ContentType = "application/zip";
                req.Headers.Add("Authorization", "Bearer " + cfg[1]);
                req.Timeout = 30000;
                using (var fs = File.OpenRead(tmp))
                {
                    req.ContentLength = fs.Length;
                    using (var rs = req.GetRequestStream()) fs.CopyTo(rs);
                }
                using (var resp = (System.Net.HttpWebResponse)req.GetResponse()) { }
                try { File.Delete(tmp); } catch { }
                Log("설정 올리기 완료: " + remote);
            }
            catch (Exception ex) { Log("설정 올리기 실패: " + ex.Message); }
        });
        t.IsBackground = true;
        t.Start();
    }

    static void DownloadProfileCloud()
    {
        Thread t = new Thread(() =>
        {
            try
            {
                var cfg = LoadSupCfg();
                if (cfg == null) { Log("설정 받기: supabase.txt 없음"); return; }
                System.Net.ServicePointManager.SecurityProtocol = (System.Net.SecurityProtocolType)3072;

                // 목록에서 최신 profiles/<code>_*.zip 찾기
                string listUrl = cfg[0] + "/storage/v1/object/list/" + cfg[2];
                string body = "{\"prefix\":\"profiles/\",\"limit\":200,\"sortBy\":{\"column\":\"name\",\"order\":\"desc\"}}";
                var lreq = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(listUrl);
                lreq.Method = "POST";
                lreq.ContentType = "application/json";
                lreq.Headers.Add("Authorization", "Bearer " + cfg[1]);
                var bytes = System.Text.Encoding.UTF8.GetBytes(body);
                lreq.ContentLength = bytes.Length;
                using (var rs = lreq.GetRequestStream()) rs.Write(bytes, 0, bytes.Length);
                string json;
                using (var resp = (System.Net.HttpWebResponse)lreq.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream())) json = sr.ReadToEnd();

                string best = null;
                foreach (System.Text.RegularExpressions.Match m in System.Text.RegularExpressions.Regex.Matches(json, "\"name\"\\s*:\\s*\"([^\"]+)\""))
                {
                    string nm = m.Groups[1].Value;
                    string key = nm.StartsWith("profiles/") ? nm : "profiles/" + nm;
                    if (!key.StartsWith("profiles/" + ProfileCode + "_")) continue;
                    if (!key.EndsWith(".zip")) continue;
                    if (best == null || string.CompareOrdinal(key, best) > 0) best = key;
                }
                if (best == null) { Log("설정 받기: 올려둔 설정이 없습니다"); return; }

                string url = cfg[0] + "/storage/v1/object/" + cfg[2] + "/" + best;
                string tmp = Path.Combine(Path.GetTempPath(), "mapleus_profile_dl.zip");
                var dreq = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
                dreq.Headers.Add("Authorization", "Bearer " + cfg[1]);
                dreq.Timeout = 30000;
                using (var resp = (System.Net.HttpWebResponse)dreq.GetResponse())
                using (var fs = File.Create(tmp)) resp.GetResponseStream().CopyTo(fs);

                ImportProfileZip(tmp);
                try { File.Delete(tmp); } catch { }
                Log("설정 받기 완료: " + best);
            }
            catch (Exception ex) { Log("설정 받기 실패: " + ex.Message); }
        });
        t.IsBackground = true;
        t.Start();
    }

    static void ImportProfileZip(string zipPath)
    {
        int n = 0;
        using (var zip = System.IO.Compression.ZipFile.OpenRead(zipPath))
        {
            foreach (var e in zip.Entries)
            {
                if (string.IsNullOrEmpty(e.Name)) continue;
                string rel = e.FullName.Replace('/', '\\');
                if (rel.Contains("..")) continue;
                string dest = Path.Combine(AppDir, rel);
                Directory.CreateDirectory(Path.GetDirectoryName(dest));
                using (var es = e.Open())
                using (var fs = File.Create(dest)) es.CopyTo(fs);
                n++;
            }
        }
        RefreshSlots();
        LoadTemplates();
        ReloadRuneTemplates();
        ReloadCharTpl();
        LoadMobTplList();
        LoadGatherTpl();
        LoadVision();
        LoadLearnSettings();
        glyphLoaded = false;
        LoadGlyphs();
        Log("설정 가져오기 완료: " + n + "개 파일 (" + Path.GetFileName(zipPath) + ")");
    }

    static void ImportProfile()
    {
        try
        {
            using (var dlg = new OpenFileDialog())
            {
                dlg.Filter = "Mapleus 설정 (*.zip)|*.zip|모든 파일 (*.*)|*.*";
                dlg.InitialDirectory = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
                if (dlg.ShowDialog() != DialogResult.OK) return;
                ImportProfileZip(dlg.FileName);
            }
        }
        catch (Exception ex) { Log("가져오기 실패: " + ex.Message); }
    }

    // ------------------------------------------------------- auto capture -----
    static bool learnEnabled;
    static string installId = "";
    static CheckBox chkLearnUpload;
    static Label lblLearnCfg, lblLearnState;

    static string LearnCfgPath { get { return Path.Combine(AppDir, "learn.cfg"); } }

    static string CleanLine(string t)
    {
        if (t == null) return "";
        return t.Trim().TrimStart('\uFEFF').Trim();
    }

    static void LoadLearnSettings()
    {
        try
        {
            if (File.Exists(LearnCfgPath))
                foreach (var ln in File.ReadAllLines(LearnCfgPath))
                {
                    var t = CleanLine(ln);
                    if (t.StartsWith("enabled=")) learnEnabled = t.Substring(8).Trim() == "1";
                    if (t.StartsWith("id=")) installId = t.Substring(3).Trim();
                }
        }
        catch { }
        if (string.IsNullOrEmpty(installId))
        {
            installId = Guid.NewGuid().ToString("N").Substring(0, 12);
            SaveLearnSettings();
        }
        if (chkLearnUpload != null) chkLearnUpload.Checked = learnEnabled;
        UpdateLearnLabel();
    }

    static void SaveLearnSettings()
    {
        try
        {
            File.WriteAllLines(LearnCfgPath, new string[] {
                "enabled=" + (learnEnabled ? "1" : "0"),
                "id=" + installId
            });
        }
        catch { }
    }

    static string[] LoadSupCfg()
    {
        try
        {
            string p = Path.Combine(AppDir, "supabase.txt");
            if (!File.Exists(p)) return null;
            string url = null, key = null, bucket = "captures";
            foreach (var ln in File.ReadAllLines(p))
            {
                var t = CleanLine(ln);
                if (t.StartsWith("url=")) url = t.Substring(4).Trim();
                else if (t.StartsWith("key=")) key = t.Substring(4).Trim();
                else if (t.StartsWith("bucket=")) bucket = t.Substring(7).Trim();
            }
            if (string.IsNullOrEmpty(url) || string.IsNullOrEmpty(key)) return null;
            if (!url.StartsWith("http")) return null;
            return new string[] { url.TrimEnd('/'), key, bucket };
        }
        catch { return null; }
    }

    static void SetLearnState(string s)
    {
        if (lblLearnState == null) return;
        try { lblLearnState.BeginInvoke((Action)delegate { lblLearnState.Text = s; }); } catch { }
    }

    static void UpdateLearnLabel()
    {
        if (lblLearnCfg == null) return;
        var cfg = LoadSupCfg();
        lblLearnCfg.Text = cfg == null ? "설정 없음 (supabase.txt)" : ("연결됨 · bucket " + cfg[2]);
        lblLearnCfg.ForeColor = cfg == null ? Bad : Good;
    }

    static void TestLearnUpload()
    {
        if (LoadSupCfg() == null) { Log("학습 전송 설정 없음 - supabase.txt 를 만들어주세요"); SetLearnState("설정 없음"); return; }
        string dir = Path.Combine(TplDir, "auto");
        string file = null;
        try
        {
            var files = Directory.GetFiles(dir, "*.bmp");
            if (files.Length > 0)
            {
                Array.Sort(files);
                file = files[files.Length - 1];
            }
        }
        catch { }
        if (file == null)
        {
            try
            {
                Directory.CreateDirectory(dir);
                file = Path.Combine(dir, "test_" + DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".bmp");
                using (var b = new Bitmap(32, 32)) b.Save(file, ImageFormat.Bmp);
            }
            catch { }
        }
        if (file == null) { Log("테스트 파일 생성 실패"); return; }
        Log("학습 전송 테스트: " + Path.GetFileName(file));
        QueueUpload(file, "test", true);
    }

    static void QueueUpload(string file, string tag)
    {
        QueueUpload(file, tag, false);
    }

    static void QueueUpload(string file, string tag, bool force)
    {
        try
        {
            if (!learnEnabled && !force) { Log("학습 업로드 건너뜀 (사용 안 함)"); return; }
            var cfg = LoadSupCfg();
            if (cfg == null) { Log("학습 업로드 건너뜀 (supabase.txt 설정 없음)"); SetLearnState("설정 없음 (supabase.txt)"); return; }
            string id = installId;
            Log("학습 업로드 시작: " + tag + " / " + Path.GetFileName(file));
            var t = new Thread(() => DoUpload(cfg, id, file, tag));
            t.IsBackground = true;
            t.Start();
        }
        catch (Exception ex) { Log("학습 업로드 준비 실패: " + ex.Message); }
    }

    static void DoUpload(string[] cfg, string id, string file, string tag)
    {
        try
        {
            System.Net.ServicePointManager.SecurityProtocol = (System.Net.SecurityProtocolType)3072;
            System.Net.ServicePointManager.Expect100Continue = false;
            string name = id + "/" + tag + "_" + DateTime.Now.ToString("yyyyMMdd_HHmmss_fff") + ".bmp";
            string url = cfg[0] + "/storage/v1/object/" + cfg[2] + "/" + name;

            var req = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
            req.Method = "POST";
            req.ContentType = "image/bmp";
            req.Headers.Add("Authorization", "Bearer " + cfg[1]);
            req.Timeout = 15000;
            req.ReadWriteTimeout = 15000;
            req.KeepAlive = false;
            using (var fs = File.OpenRead(file))
            {
                req.ContentLength = fs.Length;
                using (var rs = req.GetRequestStream()) fs.CopyTo(rs);
            }
            using (var resp = (System.Net.HttpWebResponse)req.GetResponse())
            {
                Log("학습 업로드 완료: " + name + " (" + (int)resp.StatusCode + ")");
            }
            SetLearnState("전송 완료 (" + DateTime.Now.ToString("HH:mm:ss") + ")");
        }
        catch (Exception ex)
        {
            Log("학습 업로드 실패: " + ex.Message);
            SetLearnState("전송 실패");
        }
    }

    static void AutoSavePanel(Bitmap frame, Bitmap tpl, int mx, int my, string tag)
    {
        try
        {
            if (frame == null || tpl == null || mx < 0) return;
            var r = new Rectangle(mx, my, tpl.Width, tpl.Height);
            r.Intersect(new Rectangle(0, 0, frame.Width, frame.Height));
            if (r.Width < 8 || r.Height < 8) return;
            string dir = Path.Combine(TplDir, "auto");
            Directory.CreateDirectory(dir);
            string name = tag + "_" + DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".bmp";
            string full = Path.Combine(dir, name);
            using (var crop = frame.Clone(r, PixelFormat.Format24bppRgb))
                crop.Save(full, ImageFormat.Bmp);
            Log("자동 캡처 저장: auto\\" + name);
            QueueUpload(full, tag);
        }
        catch { }
    }
    // ------------------------------------------------- detection (mob/char) --
    static Bitmap tplChar;
    static readonly System.Collections.Generic.List<Rectangle> mobBoxes = new System.Collections.Generic.List<Rectangle>();
    static readonly System.Collections.Generic.List<double> mobScores = new System.Collections.Generic.List<double>();
    static Rectangle charBox = Rectangle.Empty;
    static double charScore = 999;
    static readonly System.Collections.Generic.List<Rectangle> motionBoxes = new System.Collections.Generic.List<Rectangle>();
    static byte[] prevSmall;
    static int prevSw, prevSh;
    static void UpdateTplStatus()
    {
        if (lblTplStatus == null) return;
        int mobs = 0;
        try { mobs = Directory.GetFiles(TplDir, "*.bmp").Length; } catch { }
        lblTplStatus.Text = "템플릿: 몹 " + mobs + "개 / 캐릭터 " + (tplChar != null ? "O" : "없음");
        lblTplStatus.ForeColor = (mobs > 0 || tplChar != null) ? Good : Bad;
    }

    static void LoadMobTplList()
    {
        if (cbMobTpl == null) return;
        string keep = cbMobTpl.SelectedItem == null ? null : cbMobTpl.SelectedItem.ToString();
        cbMobTpl.Items.Clear();
        foreach (var f in Directory.GetFiles(TplDir, "*.bmp")) cbMobTpl.Items.Add(Path.GetFileNameWithoutExtension(f));
        if (keep != null && cbMobTpl.Items.Contains(keep)) cbMobTpl.SelectedItem = keep;
        else if (cbMobTpl.Items.Count > 0) cbMobTpl.SelectedIndex = 0;
        LoadSelectedMobTpl();
        UpdateTplStatus();
    }

    static void LoadSelectedMobTpl()
    {
        if (cbMobTpl == null || cbMobTpl.SelectedItem == null) { if (tplMob != null) { tplMob.Dispose(); tplMob = null; } return; }
        try
        {
            if (tplMob != null) tplMob.Dispose();
            tplMob = new Bitmap(Path.Combine(TplDir, cbMobTpl.SelectedItem.ToString() + ".bmp"));
        }
        catch { tplMob = null; }
    }

    static void ReloadCharTpl()
    {
        if (tplChar != null) { tplChar.Dispose(); tplChar = null; }
        tplChar = LoadTpl("char");
        UpdateTplStatus();
    }
    // find up to max non-overlapping matches (score <= tol)
    static void FindMobs(Bitmap frame, Bitmap tpl, double tol, int max)
    {
        mobBoxes.Clear(); mobScores.Clear();
        if (frame == null || tpl == null) return;
        int tw = tpl.Width, th = tpl.Height;
        if (frame.Width < tw + 2 || frame.Height < th + 2) return;
        byte[] tg = GrayOf(tpl);
        var cand = new System.Collections.Generic.List<int[]>();   // x, y, score*100
        var bd = frame.LockBits(new Rectangle(0, 0, frame.Width, frame.Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                int sx = Math.Max(6, tw / 6), sy = Math.Max(6, th / 6);
                for (int y = 0; y <= frame.Height - th; y += sy)
                {
                    byte* row = p + y * bd.Stride;
                    for (int x = 0; x <= frame.Width - tw; x += sx)
                    {
                        long sum = 0; int n = 0;
                        for (int ty = 0; ty < th; ty += sy)
                        {
                            byte* frow = row + ty * bd.Stride;
                            int trow = ty * tw;
                            for (int tx = 0; tx < tw; tx += sx)
                            {
                                byte b = frow[(x + tx) * 3], g = frow[(x + tx) * 3 + 1], r = frow[(x + tx) * 3 + 2];
                                int gray = (r * 30 + g * 59 + b * 11) / 100;
                                int d = gray - tg[trow + tx];
                                sum += d < 0 ? -d : d; n++;
                            }
                        }
                        double sc = n == 0 ? 999 : sum / (double)n;
                        if (sc <= tol) cand.Add(new int[] { x, y, (int)(sc * 100) });
                    }
                }
            }
        }
        finally { frame.UnlockBits(bd); }
        cand.Sort((a, b) => a[2].CompareTo(b[2]));
        foreach (var c in cand)
        {
            if (mobBoxes.Count >= max) break;
            var r = new Rectangle(c[0], c[1], tw, th);
            bool hit = false;
            foreach (var e in mobBoxes)
            {
                var i = Rectangle.Intersect(r, e);
                if (i.Width > tw / 2 && i.Height > th / 2) { hit = true; break; }
            }
            if (!hit) { mobBoxes.Add(r); mobScores.Add(c[2] / 100.0); }
        }
    }
    static void FindChar(Bitmap frame)
    {
        charBox = Rectangle.Empty; charScore = 999;
        if (frame == null || tplChar == null) return;
        int mx, my;
        charScore = MatchTemplate(frame, tplChar, out mx, out my);
        if (charScore <= (double)numTplTol.Value)
            charBox = new Rectangle(mx, my, tplChar.Width, tplChar.Height);
    }
    static void FindMotion(Bitmap frame)
    {
        motionBoxes.Clear();
        if (frame == null) return;
        int sw = 96, sh = 54;
        var small = new byte[sw * sh];
        int cw = frame.Width / sw, ch = frame.Height / sh;
        if (cw < 1 || ch < 1) return;
        var bd = frame.LockBits(new Rectangle(0, 0, frame.Width, frame.Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            unsafe
            {
                byte* p = (byte*)bd.Scan0;
                for (int j = 0; j < sh; j++)
                {
                    int y = Math.Min(frame.Height - 1, j * ch + ch / 2);
                    byte* row = p + y * bd.Stride;
                    for (int i = 0; i < sw; i++)
                    {
                        int x = Math.Min(frame.Width - 1, i * cw + cw / 2);
                        byte b = row[x * 3], g = row[x * 3 + 1], r = row[x * 3 + 2];
                        small[j * sw + i] = (byte)((r * 30 + g * 59 + b * 11) / 100);
                    }
                }
            }
        }
        finally { frame.UnlockBits(bd); }
        if (prevSmall == null || prevSw != sw || prevSh != sh)
        {
            prevSmall = small; prevSw = sw; prevSh = sh;
            return;
        }
        int minX = sw, minY = sh, maxX = -1, maxY = -1;
        for (int j = 0; j < sh; j++)
            for (int i = 0; i < sw; i++)
            {
                if (Math.Abs(small[j * sw + i] - prevSmall[j * sw + i]) > 22)
                {
                    if (i < minX) minX = i; if (i > maxX) maxX = i;
                    if (j < minY) minY = j; if (j > maxY) maxY = j;
                }
            }
        prevSmall = small;
        if (maxX > minX && maxY > minY)
        {
            var r = new Rectangle(minX * cw, minY * ch, (maxX - minX + 1) * cw, (maxY - minY + 1) * ch);
            // ignore full-screen noise
            if (r.Width < frame.Width * 0.9 || r.Height < frame.Height * 0.9) motionBoxes.Add(r);
        }
    }
    // ---------------------------------------------------------- rune/captcha --
    static Bitmap tplRunePanel, tplCapPanel;
    static Bitmap[] arrowTpl = new Bitmap[4];
    static Rectangle capRegion = Rectangle.Empty;
    static Rectangle capFocusRect = Rectangle.Empty;
    static Rectangle capConfirmRect = Rectangle.Empty;
    static Label lblCapClick;
    static CheckBox chkMouseRestore;
    static volatile bool solving;
    static volatile bool solvingNow;
    static Thread solveThread;
    static string[] ArrowNames = new string[] { "arrow_up", "arrow_down", "arrow_left", "arrow_right" };
    static int[] ArrowKeys = new int[] { 0x26, 0x28, 0x25, 0x27 };
    static Bitmap LoadTpl(string name)
    {
        try
        {
            string p = Path.Combine(TplDir, name + ".bmp");
            return File.Exists(p) ? new Bitmap(p) : null;
        }
        catch { return null; }
    }
    static void ReloadRuneTemplates()
    {
        if (tplRunePanel != null) { tplRunePanel.Dispose(); tplRunePanel = null; }
        if (tplCapPanel != null) { tplCapPanel.Dispose(); tplCapPanel = null; }
        tplRunePanel = LoadTpl("rune_panel");
        tplCapPanel = LoadTpl("captcha_panel");
        if (tplRuneObj != null) { tplRuneObj.Dispose(); tplRuneObj = null; }
        tplRuneObj = LoadTpl("rune_obj");
        if (lblRuneObj != null)
        {
            lblRuneObj.Text = tplRuneObj != null ? "룬 오브젝트: O" : "룬 오브젝트: 없음";
            lblRuneObj.ForeColor = tplRuneObj != null ? Good : Bad;
        }
        for (int i = 0; i < 4; i++)
        {
            if (arrowTpl[i] != null) { arrowTpl[i].Dispose(); arrowTpl[i] = null; }
            arrowTpl[i] = LoadTpl(ArrowNames[i]);
        }
        int have = 0;
        for (int i = 0; i < 4; i++) if (arrowTpl[i] != null) have++;
        if (lblRuneTpl != null)
            lblRuneTpl.Text = "룬 패널: " + (tplRunePanel != null ? "O" : "X") + " / 거탐 패널: " + (tplCapPanel != null ? "O" : "X");
        if (lblArrowTpl != null) lblArrowTpl.Text = "화살표: " + have + "/4 캡처됨";
    }
    static void StartSolve()
    {
        if (solving) return;
        if (tplRunePanel == null && tplCapPanel == null && tplRuneObj == null) { Log("먼저 룬/거탐 패널을 캡처해두세요"); return; }
        solving = true;
        if (lblSolve != null) { lblSolve.Text = "감시 중"; lblSolve.ForeColor = Good; }
        Log("룬/거탐 자동 해제 시작 (F12 정지)");
        solveThread = new Thread(SolveLoop);
        solveThread.IsBackground = true;
        solveThread.Start();
    }
    static void StopSolve()
    {
        if (!solving) return;
        solving = false;
        if (lblSolve != null) { lblSolve.Text = "대기"; lblSolve.ForeColor = Muted; }
        Log("룬/거탐 자동 해제 정지");
    }
    static void SetSolveText(string s)
    {
        if (lblSolve == null) return;
        try { lblSolve.BeginInvoke((Action)delegate { lblSolve.Text = s; }); } catch { }
    }

    // walk to the rune object, interact, solve the arrow panel, then walk back
    static void RuneRoutine(Bitmap frame, int ox, int oy)
    {
        if (Environment.TickCount < runeCooldownUntil) return;
        runeCooldownUntil = Environment.TickCount + 4000;

        int vkL = Vk(txtGatherLeft != null ? txtGatherLeft.Text : "Left"); if (vkL == 0) vkL = 0x25;
        int vkR = Vk(txtGatherRight != null ? txtGatherRight.Text : "Right"); if (vkR == 0) vkR = 0x27;
        int vkKey = Vk(txtRuneInteract != null ? txtRuneInteract.Text : "Space"); if (vkKey == 0) vkKey = 0x20;
        int reach = numRuneReach != null ? (int)numRuneReach.Value : 110;
        int moveMs = numRuneMove != null ? (int)numRuneMove.Value : 170;
        double tol = (double)numRuneTol.Value;

        solvingNow = true;
        SetSolveText("룬 이동 중");
        Log("룬 이동 시작");

        int wentRight = 0, wentLeft = 0;      // accumulated ms per direction

        // 1) approach
        for (int guard = 0; guard < 40 && solving; guard++)
        {
            var bmp = frame != null && guard == 0 ? frame : Capture();
            if (bmp == null) { Thread.Sleep(200); continue; }
            int nx = 0, ny = 0;
            double s = MatchTemplate(bmp, tplRuneObj, out nx, out ny);
            if (s > tol) { if (bmp != frame) bmp.Dispose(); break; }

            int meX = bmp.Width / 2;
            if (tplChar != null)
            {
                int mx, my;
                double cs = MatchTemplate(bmp, tplChar, out mx, out my);
                if (cs <= (double)numTplTol.Value) meX = mx + tplChar.Width / 2;
            }
            int nodeX = nx + tplRuneObj.Width / 2;
            int dx = nodeX - meX;
            if (bmp != frame) bmp.Dispose();

            if (Math.Abs(dx) <= reach) break;
            int vk = dx > 0 ? vkR : vkL;
            ScanKey(vk, true);
            Thread.Sleep(moveMs);
            ScanKey(vk, false);
            if (dx > 0) wentRight += moveMs; else wentLeft += moveMs;
            Thread.Sleep(120);
        }

        // 2) interact
        SetSolveText("룬 상호작용");
        ScanKey(vkKey, true); Thread.Sleep(90); ScanKey(vkKey, false);
        Log("룬 상호작용 키 입력 (" + (txtRuneInteract != null ? txtRuneInteract.Text : "Space") + ")");

        // 3) wait for the arrow panel, then solve
        bool solved = false;
        for (int t = 0; t < 14 && solving; t++)
        {
            Thread.Sleep(500);
            var bmp = Capture();
            if (bmp == null) continue;
            if (tplRunePanel != null)
            {
                int rx, ry;
                double s = MatchTemplate(bmp, tplRunePanel, out rx, out ry);
                if (s <= tol)
                {
                    SetSolveText("룬 해제 중");
                    solved = SolveRune(bmp);
                    bmp.Dispose();
                    break;
                }
            }
            bmp.Dispose();
        }
        if (!solved) Log("룬 패널이 안 떠서 해제 못함");
        else runeCooldownUntil = Environment.TickCount + 15000;

        // 4) walk back the same distance
        if (chkRuneReturn == null || chkRuneReturn.Checked)
        {
            int net = wentRight - wentLeft;         // > 0 : we moved right
            if (net > 4000) net = 4000;
            if (net < -4000) net = -4000;
            if (net != 0)
            {
                SetSolveText("원위치 복귀");
                int vk = net > 0 ? vkL : vkR;
                ScanKey(vk, true);
                Thread.Sleep(Math.Abs(net));
                ScanKey(vk, false);
                Log("원위치 복귀 (" + Math.Abs(net) + "ms)");
            }
        }
        SetSolveText("대기");
        solvingNow = false;
    }

    static void SolveLoop()
    {
        while (solving)
        {
            try
            {
                if (GetForegroundWindow() != gameHwnd) { Thread.Sleep(400); continue; }
                var bmp = Capture();
                if (bmp == null) { Thread.Sleep(400); continue; }
                bool did = false;
                if (tplRuneObj != null && chkRuneWalk != null && chkRuneWalk.Checked)
                {
                    int ox2, oy2;
                    double so = MatchTemplate(bmp, tplRuneObj, out ox2, out oy2);
                    if (so <= (double)numRuneTol.Value)
                    {
                        Log("룬 오브젝트 발견 (" + so.ToString("N1") + ")");
                        RuneRoutine(bmp, ox2, oy2);
                        did = true;
                    }
                }
                if (!did && tplRunePanel != null)
                {
                    int rx, ry;
                    double s = MatchTemplate(bmp, tplRunePanel, out rx, out ry);
                    if (s <= (double)numRuneTol.Value)
                    {
                        Log("룬 패널 감지 (" + s.ToString("N1") + ")");
                        if (SolveRune(bmp)) did = true;
                    }
                }
                if (!did && tplCapPanel != null)
                {
                    int cx, cy;
                    double s = MatchTemplate(bmp, tplCapPanel, out cx, out cy);
                    if (s <= (double)numRuneTol.Value)
                    {
                        Log("거탐 패널 감지 (" + s.ToString("N1") + ")");
                        if (SolveCaptcha(bmp)) did = true;
                    }
                }
                bmp.Dispose();
                Thread.Sleep(did ? (int)numCapWait.Value : 500);
            }
            catch (Exception ex) { Log("해제 오류: " + ex.Message); Thread.Sleep(1000); }
        }
    }
    static bool SolveRune(Bitmap frame)
    {
        solvingNow = true;
        var found = new System.Collections.Generic.List<int>();
        var xs = new System.Collections.Generic.List<int>();
        for (int i = 0; i < 4; i++)
        {
            if (arrowTpl[i] == null) continue;
            int ax, ay;
            double s = MatchTemplate(frame, arrowTpl[i], out ax, out ay);
            if (s <= (double)numRuneTol.Value)
            {
                found.Add(i);
                xs.Add(ax);
            }
        }
        if (found.Count < 4) { Log("화살표 인식 실패 (" + found.Count + "/4)"); return false; }
        // sort by x position
        var order = new System.Collections.Generic.List<int>();
        var pos = new System.Collections.Generic.List<int>(xs);
        var idx = new System.Collections.Generic.List<int>(found);
        while (idx.Count > 0)
        {
            int min = 0;
            for (int k = 1; k < pos.Count; k++) if (pos[k] < pos[min]) min = k;
            order.Add(idx[min]);
            idx.RemoveAt(min); pos.RemoveAt(min);
        }
        AutoSavePanel(frame, tplRunePanel, lastTplPos.X, lastTplPos.Y, "rune");
        string seq = "";
        foreach (int d in order) { Tap(ArrowKeys[d]); seq += (d == 0 ? "↑" : d == 1 ? "↓" : d == 2 ? "←" : "→"); Thread.Sleep(180); }
        Tap(Vk(txtRuneConfirm.Text));
        Log("룬 해제: " + seq);
        return true;
    }
    // ------------------------------------------------------------- mouse ----
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);

    static void UpdateCapLabels()
    {
        if (lblCapClick == null) return;
        string a = capFocusRect.IsEmpty ? "입력전 X" : "입력전 O";
        string b = capConfirmRect.IsEmpty ? "확인 X" : "확인 O";
        lblCapClick.Text = "클릭: " + a + " / " + b + (capConfirmRect.IsEmpty ? "  (Enter 사용)" : "");
        lblCapClick.ForeColor = (!capFocusRect.IsEmpty || !capConfirmRect.IsEmpty) ? Good : Muted;
    }

    // norm = 0..10000 좌표계, 클릭 지점은 영역의 중심
    static void ClickNormalized(Rectangle norm)
    {
        try
        {
            if (norm.IsEmpty || gameHwnd == IntPtr.Zero) { Log("클릭 취소: 지점/창 없음"); return; }
            RECT rc;
            if (!GetClientRect(gameHwnd, out rc)) { Log("클릭 취소: GetClientRect 실패"); return; }
            int cw = rc.R - rc.L, chh = rc.B - rc.T;
            if (cw <= 0 || chh <= 0) { Log("클릭 취소: 창 크기 0"); return; }
            int cx = (int)((norm.X + norm.Width / 2.0) * cw / 10000.0);
            int cy = (int)((norm.Y + norm.Height / 2.0) * chh / 10000.0);
            POINT p; p.X = cx; p.Y = cy;
            if (!ClientToScreen(gameHwnd, ref p)) { Log("클릭 취소: ClientToScreen 실패"); return; }

            POINT old; GetCursorPos(out old);
            SetCursorPos(p.X, p.Y);
            Thread.Sleep(70);
            mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(45);
            mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(70);
            if (chkMouseRestore == null || chkMouseRestore.Checked) SetCursorPos(old.X, old.Y);
            Log("마우스 클릭: (" + p.X + ", " + p.Y + ")");
        }
        catch (Exception ex) { Log("클릭 오류: " + ex.Message); }
    }

    // ------------------------------------------- captcha glyph learning (auto) --
    static string GlyphDir { get { string d = Path.Combine(AppDir, "glyphs"); if (!Directory.Exists(d)) Directory.CreateDirectory(d); return d; } }
    static readonly Dictionary<char, List<float[]>> glyphLib = new Dictionary<char, List<float[]>>();
    static bool glyphLoaded;

    static void LoadGlyphs()
    {
        if (glyphLoaded) return;
        glyphLoaded = true;
        int total = 0;
        try
        {
            foreach (var dir in Directory.GetDirectories(GlyphDir))
            {
                string nm = Path.GetFileName(dir);
                if (nm.Length != 1) continue;
                var list = new List<float[]>();
                foreach (var f in Directory.GetFiles(dir, "*.png"))
                {
                    try { using (var b = new Bitmap(f)) list.Add(Feature(b)); } catch { }
                }
                if (list.Count > 0) { glyphLib[nm[0]] = list; total += list.Count; }
            }
        }
        catch { }
        if (total > 0)
        {
            string chars = "";
            foreach (var k in glyphLib.Keys) chars += k;
            Log("글자 라이브러리: " + total + "개 / " + glyphLib.Count + "자 (" + chars + ")");
        }
    }

    static float[] Feature(Bitmap src)
    {
        // ink bounding box
        int minX = src.Width, minY = src.Height, maxX = -1, maxY = -1;
        for (int y = 0; y < src.Height; y++)
            for (int x = 0; x < src.Width; x++)
            {
                var c = src.GetPixel(x, y);
                int g = (c.R * 30 + c.G * 59 + c.B * 11) / 100;
                if (g < 128)
                {
                    if (x < minX) minX = x; if (x > maxX) maxX = x;
                    if (y < minY) minY = y; if (y > maxY) maxY = y;
                }
            }
        if (maxX < minX || maxY < minY) { minX = 0; minY = 0; maxX = src.Width - 1; maxY = src.Height - 1; }
        int bw = maxX - minX + 1, bh = maxY - minY + 1;

        var f = new float[32 * 32];
        for (int y = 0; y < 32; y++)
            for (int x = 0; x < 32; x++)
            {
                int sx = minX + x * bw / 32;
                int sy = minY + y * bh / 32;
                if (sx >= src.Width) sx = src.Width - 1;
                if (sy >= src.Height) sy = src.Height - 1;
                var c = src.GetPixel(sx, sy);
                int g = (c.R * 30 + c.G * 59 + c.B * 11) / 100;
                f[y * 32 + x] = 1f - g / 255f;
            }
        return f;
    }

    static double Sim(float[] a, float[] b)
    {
        double s = 0;
        for (int i = 0; i < a.Length; i++) s += Math.Abs(a[i] - b[i]);
        return 1.0 - s / a.Length;
    }

    static List<Rectangle> Segments(Bitmap crop)
    {
        int w = crop.Width, h = crop.Height;
        var gray = new int[w * h];
        var hist = new int[256];
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
            {
                var c = crop.GetPixel(x, y);
                int g = (c.R * 30 + c.G * 59 + c.B * 11) / 100;
                gray[y * w + x] = g;
                hist[g]++;
            }
        int total = w * h; double sum = 0;
        for (int i = 0; i < 256; i++) sum += i * hist[i];
        double sumB = 0; int wB = 0; double best = -1; int th = 128;
        for (int t = 0; t < 256; t++)
        {
            wB += hist[t]; if (wB == 0) continue;
            int wF = total - wB; if (wF == 0) break;
            sumB += t * hist[t];
            double mB = sumB / wB, mF = (sum - sumB) / wF;
            double bt = wB * (double)wF * (mB - mF) * (mB - mF);
            if (bt > best) { best = bt; th = t; }
        }
        var ink = new int[w];
        for (int x = 0; x < w; x++)
        {
            int n = 0;
            for (int y = 0; y < h; y++) if (gray[y * w + x] <= th) n++;
            ink[x] = n;
        }
        int minInk = Math.Max(1, h / 20);
        var segs = new List<Rectangle>();
        int start = -1, gap = 0;
        for (int x = 0; x < w; x++)
        {
            bool on = ink[x] >= minInk;
            if (on) { if (start < 0) start = x; gap = 0; }
            else if (start >= 0)
            {
                gap++;
                if (gap >= 5)
                {
                    segs.Add(new Rectangle(start, 0, x - gap - start + 1, h));
                    start = -1; gap = 0;
                }
            }
        }
        if (start >= 0) segs.Add(new Rectangle(start, 0, w - start, h));

        var ok = new List<Rectangle>();
        foreach (var s in segs) if (s.Width >= Math.Max(3, w / 40)) ok.Add(s);
        return ok;
    }

    static string RecognizeByGlyphs(Bitmap crop)
    {
        try
        {
            LoadGlyphs();
            if (glyphLib.Count < 8) return null;
            var segs = Segments(crop);
            if (segs.Count < 2) return null;

            var sb = new StringBuilder();
            foreach (var r in segs)
            {
                using (var seg = crop.Clone(r, PixelFormat.Format24bppRgb))
                {
                    var f = Feature(seg);
                    char bestCh = '?';
                    double s1 = -1, s2 = -1;
                    foreach (var kv in glyphLib)
                        foreach (var g in kv.Value)
                        {
                            double sim = Sim(f, g);
                            if (sim > s1) { s2 = s1; s1 = sim; bestCh = kv.Key; }
                            else if (sim > s2) s2 = sim;
                        }
                    if (s1 < 0.82 || (s1 - s2) < 0.015)
                    {
                        Log("글자 매칭 불확실 (" + s1.ToString("N2") + ")");
                        return null;
                    }
                    sb.Append(bestCh);
                }
            }
            return sb.ToString();
        }
        catch { return null; }
    }

    static void LearnGlyphs(Bitmap crop, string text)
    {
        try
        {
            var segs = Segments(crop);
            if (segs.Count == 0 || segs.Count != text.Length) return;
            int added = 0;
            for (int i = 0; i < segs.Count; i++)
            {
                char ch = text[i];
                if (!char.IsLetterOrDigit(ch)) continue;
                string dir = Path.Combine(GlyphDir, ch.ToString());
                Directory.CreateDirectory(dir);
                if (Directory.GetFiles(dir, "*.png").Length >= 40) continue;
                using (var seg = crop.Clone(segs[i], PixelFormat.Format24bppRgb))
                    seg.Save(Path.Combine(dir, DateTime.Now.ToString("HHmmss_fff") + "_" + i + ".png"), ImageFormat.Png);
                added++;
            }
            glyphLoaded = false;
            if (added > 0) Log("글자 학습: " + text + " → " + added + "자 저장");
        }
        catch { }
    }

    static bool SolveCaptcha(Bitmap frame)
    {
        solvingNow = true;
        if (capRegion.IsEmpty) { Log("거탐 글자 영역이 지정되지 않음"); return false; }
        var r = Scale(capRegion, frame.Width, frame.Height);
        r.Intersect(new Rectangle(0, 0, frame.Width, frame.Height));
        if (r.Width < 4 || r.Height < 4) return false;
        string dir = Path.Combine(AppDir, "ocr_tmp");
        Directory.CreateDirectory(dir);
        string png = Path.Combine(dir, "cap.png");
        string txt = Path.Combine(dir, "cap.txt");
        try
        {
            var crop = frame.Clone(r, PixelFormat.Format24bppRgb);
            try
            {
                crop.Save(png, ImageFormat.Png);
                string text = RecognizeByGlyphs(crop);
                if (text == null)
                {
                    if (File.Exists(txt)) File.Delete(txt);
                    string ocr = Path.Combine(AppDir, "ocr.ps1");
                    if (!File.Exists(ocr)) { Log("ocr.ps1 없음"); return false; }
                    string dbg = Path.Combine(dir, "ocr_debug.txt");
                    var psi = new ProcessStartInfo("powershell",
                        "-NoProfile -ExecutionPolicy Bypass -File \"" + ocr + "\" -Path \"" + png + "\" -Lang " +
                        (string.IsNullOrWhiteSpace(txtOcrLang.Text) ? "ko-KR" : txtOcrLang.Text.Trim()) +
                        " -Out \"" + txt + "\" -DebugInfo \"" + dbg + "\"");
                    psi.UseShellExecute = false;
                    psi.CreateNoWindow = true;
                    var p = Process.Start(psi);
                    p.WaitForExit(8000);
                    if (!File.Exists(txt)) { Log("OCR 실패"); return false; }
                    text = File.ReadAllText(txt).Trim();
                }
                else Log("글자 매칭: " + text);

                if (text.Length == 0)
                {
                    try
                    {
                        string fails = Path.Combine(dir, "fail");
                        Directory.CreateDirectory(fails);
                        string fp = Path.Combine(fails, "fail_" + DateTime.Now.ToString("MMdd_HHmmss") + ".png");
                        File.Copy(png, fp, true);
                        QueueUpload(fp, "capfail");
                    }
                    catch { }
                    Log("OCR 결과 없음 (ocr_debug.txt, ocr_tmp\\fail 확인)");
                    return false;
                }
                if (GetForegroundWindow() != gameHwnd) { Log("거탐: 게임 창이 앞에 있지 않아 입력 취소"); return false; }
                if (!capFocusRect.IsEmpty) { ClickNormalized(capFocusRect); Thread.Sleep(250); }
                TypeUnicode(text);
                Thread.Sleep(250);
                if (!capConfirmRect.IsEmpty) { ClickNormalized(capConfirmRect); Thread.Sleep(150); }
                else Tap(0x0D);
                Log("거탐 입력: " + text);

                // 패널이 사라졌으면 정답 → 글자를 자동 학습
                if (tplCapPanel != null)
                {
                    Thread.Sleep(900);
                    var after = Capture();
                    if (after != null)
                    {
                        int ax2, ay2;
                        double s2 = MatchTemplate(after, tplCapPanel, out ax2, out ay2);
                        after.Dispose();
                        if (s2 > (double)numRuneTol.Value)
                        {
                            LearnGlyphs(crop, text);
                            Log("거탐 해제 확인");
                        }
                        else Log("거탐 실패 (패널 유지)");
                    }
                }
                return true;
            }
            finally { try { crop.Dispose(); } catch { } }
        }
        catch (Exception ex) { Log("거탐 오류: " + ex.Message); return false; }
    }
    [StructLayout(LayoutKind.Sequential)]
    struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    struct INPUT { public uint type; public KEYBDINPUT ki; public int pad1, pad2; }
    [DllImport("user32.dll", SetLastError = true)]
    static extern uint SendInput(uint n, INPUT[] inputs, int size);
    static void TypeUnicode(string text)
    {
        foreach (char ch in text)
        {
            if (ch == '\r' || ch == '\n') continue;
            var down = new INPUT(); down.type = 1;
            down.ki.wScan = ch; down.ki.dwFlags = 0x0004;
            var up = new INPUT(); up.type = 1;
            up.ki.wScan = ch; up.ki.dwFlags = 0x0004 | 0x0002;
            SendInput(2, new INPUT[] { down, up }, Marshal.SizeOf(typeof(INPUT)));
            Thread.Sleep(25);
        }
    }
    // ------------------------------------------------------------ settings ---
    static string VisionPath { get { return Path.Combine(AppDir, "vision.json"); } }

    static void SaveVision()
    {
        try
        {
            var sb = new StringBuilder();
            sb.AppendLine("{");
            sb.AppendFormat(" \"hp\":[{0},{1},{2},{3}],\n", hpRect.X, hpRect.Y, hpRect.Width, hpRect.Height);
            sb.AppendFormat(" \"target\":[{0},{1},{2},{3}],\n", targetRect.X, targetRect.Y, targetRect.Width, targetRect.Height);
            sb.AppendFormat(" \"capregion\":[{0},{1},{2},{3}],\n", capRegion.X, capRegion.Y, capRegion.Width, capRegion.Height);
            sb.AppendFormat(" \"capfocus\":[{0},{1},{2},{3}],\n", capFocusRect.X, capFocusRect.Y, capFocusRect.Width, capFocusRect.Height);
            sb.AppendFormat(" \"capconfirm\":[{0},{1},{2},{3}],\n", capConfirmRect.X, capConfirmRect.Y, capConfirmRect.Width, capConfirmRect.Height);
            sb.AppendFormat(" \"color\":[{0},{1},{2}]\n", targetColor.R, targetColor.G, targetColor.B);
            sb.AppendLine("}");
            File.WriteAllText(VisionPath, sb.ToString());
        }
        catch { }
    }

    static void LoadVision()
    {
        try
        {
            if (!File.Exists(VisionPath)) return;
            string t = File.ReadAllText(VisionPath);
            var m = System.Text.RegularExpressions.Regex.Match(t, "\"hp\":\\[(-?\\d+),(-?\\d+),(-?\\d+),(-?\\d+)\\]");
            if (m.Success) hpRect = new Rectangle(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value));
            m = System.Text.RegularExpressions.Regex.Match(t, "\"target\":\\[(-?\\d+),(-?\\d+),(-?\\d+),(-?\\d+)\\]");
            if (m.Success) targetRect = new Rectangle(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value));
            m = System.Text.RegularExpressions.Regex.Match(t, "\"capregion\":\\[(-?\\d+),(-?\\d+),(-?\\d+),(-?\\d+)\\]");
            if (m.Success) capRegion = new Rectangle(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value));
            m = System.Text.RegularExpressions.Regex.Match(t, "\"capfocus\":\\[(-?\\d+),(-?\\d+),(-?\\d+),(-?\\d+)\\]");
            if (m.Success) capFocusRect = new Rectangle(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value));
            m = System.Text.RegularExpressions.Regex.Match(t, "\"capconfirm\":\\[(-?\\d+),(-?\\d+),(-?\\d+),(-?\\d+)\\]");
            if (m.Success) capConfirmRect = new Rectangle(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value), int.Parse(m.Groups[4].Value));
            UpdateCapLabels();
            m = System.Text.RegularExpressions.Regex.Match(t, "\"color\":\\[(\\d+),(\\d+),(\\d+)\\]");
            if (m.Success) targetColor = Color.FromArgb(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value));
        }
        catch { }
    }
}