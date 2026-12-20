// ---------------------------------------------------------------------------
// PINNACLE AI AGENT - Unified offline installer (WinForms UI)
// ---------------------------------------------------------------------------
// Structure: [ stub.exe ][ payload.7z ][ Int64 archive length ]
//
// Modern 3-step wizard: choose components -> settings -> install + report.
// Offline-only, per-user paths, no admin by default.
//
// Branding: PINNACLE AI AGENT | Developed by Elhussieny Tohamy
// ---------------------------------------------------------------------------
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

internal static class Program
{
    private const string AppName = "PINNACLE AI AGENT";
    private const string Developer = "Elhussieny Tohamy";

    // PINNACLE brand colors (dark modern theme)
    private static readonly Color COL_BG = ColorTranslator.FromHtml("#0a0b12");
    private static readonly Color COL_PANEL = ColorTranslator.FromHtml("#14161f");
    private static readonly Color COL_SURFACE = ColorTranslator.FromHtml("#1c1f2a");
    private static readonly Color COL_BORDER = ColorTranslator.FromHtml("#2a2e3a");
    private static readonly Color COL_TEXT = ColorTranslator.FromHtml("#e8eaf0");
    private static readonly Color COL_TEXT_DIM = ColorTranslator.FromHtml("#9aa3b2");
    private static readonly Color COL_ACCENT = ColorTranslator.FromHtml("#2563eb");
    private static readonly Color COL_ACCENT_HOVER = ColorTranslator.FromHtml("#1d4ed8");
    private static readonly Color COL_SUCCESS = ColorTranslator.FromHtml("#10b981");
    private static readonly Color COL_WARNING = ColorTranslator.FromHtml("#f59e0b");
    private static readonly Color COL_ERROR = ColorTranslator.FromHtml("#ef4444");

    private static Form mainForm;
    private static Panel stepContainer;
    private static Label stepTitle;
    private static Label stepSubtitle;
    private static Panel navPanel;
    private static Button btnBack;
    private static Button btnNext;
    private static Button btnCancel;

    private static int currentStep = 0;
    private static readonly int TotalSteps = 3;

    // Step panels (built once, shown/hidden by ShowStep)
    private static Panel panelComponents;
    private static Panel panelSettings;
    private static Panel panelInstall;

    // Selection state
    private static bool platformChecked = true;
    private static readonly Dictionary<string, bool> hostChecked = new Dictionary<string, bool>();
    private static readonly Dictionary<string, HashSet<string>> hostVersions = new Dictionary<string, HashSet<string>>();
    private static string writeMode = "deny";
    private static bool configureClients = false;
    private static bool createShortcut = true;

    private static bool scriptInstallRequested = false;

    [STAThread]
    private static int Main(string[] args)
    {
        bool quiet = false;
        bool skipVerify = false;
        foreach (string arg in args)
        {
            string a = arg.ToLowerInvariant();
            if (a == "-quiet") quiet = true;
            else if (a == "-skipverify") skipVerify = true;
            else if (a == "-verify") skipVerify = false;
        }

        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);

        foreach (string id in new string[] { "revit", "autocad", "civil3d", "navisworks", "rhino", "sketchup" })
        {
            hostChecked[id] = false;
            hostVersions[id] = new HashSet<string>();
        }

        try
        {
            BuildUI();
            Application.Run(mainForm);

            if (scriptInstallRequested)
                return RunEngine(quiet, skipVerify);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show(AppName + "\n\nError: " + ex.Message,
                AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static void BuildUI()
    {
        mainForm = new Form
        {
            Text = AppName + " - Unified Offline Installer",
            BackColor = COL_BG,
            StartPosition = FormStartPosition.CenterScreen,
            Size = new Size(900, 650),
            MinimumSize = new Size(800, 550),
            FormBorderStyle = FormBorderStyle.FixedSingle,
            MaximizeBox = false
        };

        // ---------- Header (brand) ----------
        Panel header = new Panel { Dock = DockStyle.Top, Height = 110, BackColor = COL_PANEL };
        PictureBox logoPic = new PictureBox
        {
            Size = new Size(40, 40), Location = new Point(24, 35),
            SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.Transparent
        };
        try
        {
            string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
            string iconPath = Path.Combine(dir, "app_icon.ico");
            if (File.Exists(iconPath)) logoPic.Image = new Icon(iconPath).ToBitmap();
        }
        catch { }
        Label titleLbl = new Label
        {
            Text = AppName, Location = new Point(74, 22), AutoSize = true,
            Font = new Font("Segoe UI", 16f, FontStyle.Bold), ForeColor = COL_TEXT, BackColor = Color.Transparent
        };
        Label subLbl = new Label
        {
            Text = "Unified Offline Installer  •  CAD/BIM MCP Servers + Platform",
            Location = new Point(74, 50), AutoSize = true,
            Font = new Font("Segoe UI", 9f), ForeColor = COL_TEXT_DIM, BackColor = Color.Transparent
        };
        Label devLbl = new Label
        {
            Text = "Developed by " + Developer,
            AutoSize = true,
            Font = new Font("Segoe UI", 8.5f, FontStyle.Italic), ForeColor = COL_ACCENT, BackColor = Color.Transparent,
            Anchor = AnchorStyles.Right | AnchorStyles.Bottom
        };
        devLbl.Location = new Point(header.Width - devLbl.Width - 24, header.Height - devLbl.Height - 10);
        header.Resize += delegate(object s, EventArgs e)
        {
            devLbl.Location = new Point(header.Width - devLbl.Width - 24, header.Height - devLbl.Height - 10);
        };
        header.Controls.AddRange(new Control[] { logoPic, titleLbl, subLbl, devLbl });
        mainForm.Controls.Add(header);

        // ---------- Step container ----------
        stepContainer = new Panel
        {
            Dock = DockStyle.Fill, BackColor = COL_BG, Padding = new Padding(24, 20, 24, 0)
        };
        mainForm.Controls.Add(stepContainer);

        // ---------- Build step panels ----------
        panelComponents = BuildComponentsPanel();
        panelSettings = BuildSettingsPanel();
        panelInstall = BuildInstallPanel();

        // ---------- Navigation (bottom) ----------
        navPanel = new Panel
        {
            Dock = DockStyle.Bottom, Height = 64, BackColor = COL_PANEL, Padding = new Padding(20, 12, 20, 12)
        };
        btnCancel = MakeNavButton("إلغاء", false);
        btnCancel.ForeColor = COL_TEXT_DIM;
        btnCancel.Location = new Point(20, 16);
        btnCancel.Click += delegate(object s, EventArgs e) { Application.Exit(); };

        btnBack = MakeNavButton("‹ السابق", false);
        btnBack.Location = new Point(0, 16);
        btnBack.Click += delegate(object s, EventArgs e) { PreviousStep(); };

        btnNext = MakeNavButton("التالي ›", true);
        btnNext.Location = new Point(0, 16);
        btnNext.Click += delegate(object s, EventArgs e) { NextStep(); };

        navPanel.Controls.AddRange(new Control[] { btnCancel, btnBack, btnNext });
        navPanel.Resize += delegate(object s, EventArgs e) { RelayoutNav(); };
        RelayoutNav();
        mainForm.Controls.Add(navPanel);

        ShowStep(0);
    }

    private static void RelayoutNav()
    {
        btnCancel.Location = new Point(20, 16);
        btnBack.Location = new Point(navPanel.Width / 2 - 150, 16);
        btnNext.Location = new Point(navPanel.Width - 110 - 20, 16);
    }

    private static Button MakeNavButton(string text, bool accent)
    {
        return new Button
        {
            Text = text, Size = new Size(110, 34), FlatStyle = FlatStyle.Flat,
            Font = new Font("Segoe UI", 9.5f),
            BackColor = accent ? COL_ACCENT : COL_SURFACE,
            ForeColor = accent ? Color.White : COL_TEXT,
            FlatAppearance = { BorderSize = 0, MouseOverBackColor = accent ? COL_ACCENT_HOVER : COL_BORDER },
            Cursor = Cursors.Hand
        };
    }

    private static void ShowStep(int index)
    {
        currentStep = index;
        stepContainer.Controls.Clear();

        Panel titleArea = new Panel { Dock = DockStyle.Top, Height = 70, BackColor = Color.Transparent };
        stepTitle = new Label
        {
            Text = GetStepTitle(index), Location = new Point(0, 10), AutoSize = true,
            Font = new Font("Segoe UI", 13f, FontStyle.Bold), ForeColor = COL_TEXT, BackColor = Color.Transparent
        };
        stepSubtitle = new Label
        {
            Text = GetStepSubtitle(index), Location = new Point(0, 38), AutoSize = true,
            Font = new Font("Segoe UI", 9.5f), ForeColor = COL_TEXT_DIM, BackColor = Color.Transparent
        };
        titleArea.Controls.AddRange(new Control[] { stepTitle, stepSubtitle });
        stepContainer.Controls.Add(titleArea);

        Panel content;
        if (index == 0) content = panelComponents;
        else if (index == 1) content = panelSettings;
        else content = panelInstall;
        content.Dock = DockStyle.Fill;
        stepContainer.Controls.Add(content);

        btnBack.Enabled = index > 0;
        btnNext.Text = (index == TotalSteps - 1) ? "تثبيت" : "التالي ›";
        btnNext.Enabled = CanGoNext(index);
    }

    private static string GetStepTitle(int i)
    {
        if (i == 0) return "اختر المكوّنات";
        if (i == 1) return "الإعدادات";
        if (i == 2) return "التثبيت والتقرير";
        return "";
    }

    private static string GetStepSubtitle(int i)
    {
        if (i == 0) return "حدّد المنصّة وبرامج CAD/BIM التي تريد تثبيتها، وإصدارات كل برنامج.";
        if (i == 1) return "ضبط سياسة الكتابة (writeMode) والخيارات العامة قبل التثبيت.";
        if (i == 2) return "مراجعة الاختيار، بدء التثبيت، وعرض التقرير النهائي.";
        return "";
    }

    private static bool CanGoNext(int i)
    {
        if (i == 0)
        {
            if (platformChecked) return true;
            foreach (bool v in hostChecked.Values) { if (v) return true; }
            return false;
        }
        return true;
    }

    private static void NextStep()
    {
        if (currentStep == TotalSteps - 1)
        {
            scriptInstallRequested = true;
            Application.Exit();
            return;
        }
        ShowStep(currentStep + 1);
    }

    private static void PreviousStep()
    {
        if (currentStep > 0) ShowStep(currentStep - 1);
    }

    // ================= Step 1: Components =================
    private static Panel BuildComponentsPanel()
    {
        Panel content = new Panel
        {
            Dock = DockStyle.Fill, BackColor = Color.Transparent,
            AutoScroll = true, Padding = new Padding(0, 10, 20, 0)
        };

        // Platform card
        Panel platCard = MakeCard("المنصّة (PINNACLE AI AGENT)",
            "Node.js • .NET 8 • Python + wheelhouse • uv • DSH • Hub • Switch • Pack-AEC", true);
        CheckBox platChk = (CheckBox)platCard.Controls[0];
        platChk.Checked = platformChecked;
        platChk.CheckedChanged += delegate(object s, EventArgs e)
        {
            platformChecked = platChk.Checked;
            btnNext.Enabled = CanGoNext(0);
        };
        platCard.Controls.Add(MakeInfoLabel("المكوّنات الأساسية للهب ومحوّلات MCP. مطلوبة لتشغيل أي خادم."));
        content.Controls.Add(platCard);

        // Hosts card
        Panel hostsCard = MakeCard("برامج CAD/BIM والملحقات",
            "اختر البرامج وإصداراتها للتثبيت. الإصدارات غير المتوفّرة في الحزمة مخفية تلقائيًا.", false);
        FlowLayoutPanel flow = new FlowLayoutPanel
        {
            AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Color.Transparent
        };

        object[] hosts = new object[] {
            new { id="revit", title="Autodesk Revit", versions=new string[]{"2022","2023","2024","2025","2026","2027"}, note="" },
            new { id="autocad", title="AutoCAD", versions=new string[]{"2021","2022","2023","2024","2025","2026"}, note="الإصدار 2027 غير متوفّر في هذه الحزمة" },
            new { id="civil3d", title="Civil 3D", versions=new string[]{"2026","2027"}, note="الإصدارات 2023-2025 قيد الإعداد" },
            new { id="navisworks", title="Navisworks", versions=new string[]{}, note="الملفات الثنائية قيد الإعداد - غير متوفّرة حاليًا" },
            new { id="rhino", title="Rhino", versions=new string[]{"8"}, note="الإصدار 7 غير مدعوم في هذه الحزمة" },
            new { id="sketchup", title="SketchUp", versions=new string[]{"2021","2022","2023","2024","2025","2026"}, note="" }
        };

        foreach (var host in hosts)
        {
            string hid = (string)host.GetType().GetProperty("id").GetValue(host, null);
            string htitle = (string)host.GetType().GetProperty("title").GetValue(host, null);
            string[] hversions = (string[])host.GetType().GetProperty("versions").GetValue(host, null);
            string hnote = (string)host.GetType().GetProperty("note").GetValue(host, null);

            Panel hp = new Panel { Size = new Size(flow.Width - 20, 100), BackColor = COL_SURFACE, Margin = new Padding(0, 0, 0, 8) };
            CheckBox chk = new CheckBox
            {
                Text = htitle, Location = new Point(14, 10), AutoSize = true,
                Font = new Font("Segoe UI", 10f, FontStyle.Bold), ForeColor = COL_TEXT, BackColor = Color.Transparent
            };
            hostChecked[hid] = false;
            string chkId = hid;
            chk.CheckedChanged += delegate(object s, EventArgs e)
            {
                hostChecked[chkId] = chk.Checked;
                btnNext.Enabled = CanGoNext(0);
            };
            hp.Controls.Add(chk);

            string verText;
            if (hversions.Length > 0)
                verText = "الإصدارات المتوفّرة: " + string.Join("  ", hversions);
            else
                verText = hnote;
            Label verLabel = new Label
            {
                Text = verText, Location = new Point(14, 36), AutoSize = true,
                Font = new Font("Segoe UI", 8.5f), ForeColor = COL_TEXT_DIM, BackColor = Color.Transparent
            };
            hp.Controls.Add(verLabel);

            if (hversions.Length > 0)
            {
                FlowLayoutPanel vf = new FlowLayoutPanel
                {
                    Location = new Point(14, 56), AutoSize = true,
                    FlowDirection = FlowDirection.LeftToRight, BackColor = Color.Transparent
                };
                foreach (string ver in hversions)
                {
                    CheckBox vchk = new CheckBox
                    {
                        Text = ver, AutoSize = true, Font = new Font("Segoe UI", 8.5f),
                        ForeColor = COL_TEXT_DIM, BackColor = Color.Transparent, Margin = new Padding(0, 0, 10, 0)
                    };
                    string vid = hid; string vver = ver;
                    vchk.CheckedChanged += delegate(object s, EventArgs e)
                    {
                        if (vchk.Checked) hostVersions[vid].Add(vver);
                        else hostVersions[vid].Remove(vver);
                        btnNext.Enabled = CanGoNext(0);
                    };
                    vf.Controls.Add(vchk);
                }
                hp.Controls.Add(vf);
            }
            else
            {
                Label noteLbl = new Label
                {
                    Text = hnote, Location = new Point(14, 60), AutoSize = true,
                    Font = new Font("Segoe UI", 8.5f), ForeColor = COL_WARNING, BackColor = Color.Transparent
                };
                hp.Controls.Add(noteLbl);
            }
            flow.Controls.Add(hp);
        }
        hostsCard.Controls.Add(flow);
        content.Controls.Add(hostsCard);
        return content;
    }

    // ================= Step 2: Settings =================
    private static Panel BuildSettingsPanel()
    {
        Panel content = new Panel
        {
            Dock = DockStyle.Fill, BackColor = Color.Transparent,
            AutoScroll = true, Padding = new Padding(0, 10, 20, 0)
        };
        Panel card = MakeCard("الإعدادات العامة",
            "تُطبّق هذه الإعدادات على كل المكوّنات المختارة.", false);

        int y = 14;
        Panel wmPanel = new Panel { Size = new Size(card.Width - 28, 44), BackColor = COL_SURFACE, Location = new Point(14, y) };
        Label wmLabel = new Label
        {
            Text = "سياسة الكتابة (writeMode):", Location = new Point(14, 10), AutoSize = true,
            Font = new Font("Segoe UI", 9.5f), ForeColor = COL_TEXT, BackColor = Color.Transparent
        };
        ComboBox wmCombo = new ComboBox
        {
            Location = new Point(170, 8), Size = new Size(150, 24), DropDownStyle = ComboBoxStyle.DropDownList,
            Font = new Font("Segoe UI", 9f)
        };
        wmCombo.Items.AddRange(new object[] { "deny — الرفض التام", "confirm — طلب تأكيد", "allow — السماح" });
        wmCombo.SelectedIndex = 0;
        wmCombo.SelectedIndexChanged += delegate(object s, EventArgs e)
        {
            int idx = wmCombo.SelectedIndex;
            if (idx == 0) writeMode = "deny";
            else if (idx == 1) writeMode = "confirm";
            else writeMode = "allow";
        };
        wmPanel.Controls.AddRange(new Control[] { wmLabel, wmCombo });
        card.Controls.Add(wmPanel);
        y += wmPanel.Bottom + 16;

        CheckBox clientsChk = new CheckBox
        {
            Text = "تهيئة عملاء MCP خارجيين (OpenCode / Claude / ChatGPT)",
            Location = new Point(14, y), AutoSize = true, Font = new Font("Segoe UI", 9f),
            ForeColor = COL_TEXT, BackColor = Color.Transparent, Checked = configureClients
        };
        clientsChk.CheckedChanged += delegate(object s, EventArgs e) { configureClients = clientsChk.Checked; };
        card.Controls.Add(clientsChk);
        y += clientsChk.Height + 8;

        CheckBox shortChk = new CheckBox
        {
            Text = "إنشاء اختصار على سطح المكتب",
            Location = new Point(14, y), AutoSize = true, Font = new Font("Segoe UI", 9f),
            ForeColor = COL_TEXT, BackColor = Color.Transparent, Checked = createShortcut
        };
        shortChk.CheckedChanged += delegate(object s, EventArgs e) { createShortcut = shortChk.Checked; };
        card.Controls.Add(shortChk);
        y += shortChk.Height + 14;

        card.Controls.Add(MakeInfoLabel("يُحفظ switch.json في %USERPROFILE%\\.dsh\\pinnacle-hub\\switch.json\nويحتفظ بحالة الوحدات غير المختارة عند إعادة التثبيت."));
        content.Controls.Add(card);
        return content;
    }

    // ================= Step 3: Install/Report =================
    private static Panel BuildInstallPanel()
    {
        Panel content = new Panel
        {
            Dock = DockStyle.Fill, BackColor = Color.Transparent,
            AutoScroll = true, Padding = new Padding(0, 10, 20, 0)
        };
        Panel card = MakeCard("التثبيت",
            "اضغط \"تثبيت\" لبدء التثبيت غير المتصل (offline). لا يتطلب إنترنت ولا صلاحيات مدير.", false);

        Label progressLbl = new Label
        {
            Text = "جاهز للبدء", Location = new Point(14, 80), AutoSize = true,
            Font = new Font("Segoe UI", 9.5f), ForeColor = COL_TEXT_DIM, BackColor = Color.Transparent
        };
        card.Controls.Add(progressLbl);

        ProgressBar progress = new ProgressBar
        {
            Location = new Point(14, 106), Size = new Size(card.Width - 28, 20), Style = ProgressBarStyle.Continuous
        };
        card.Controls.Add(progress);

        TextBox logBox = new TextBox
        {
            Location = new Point(14, 136), Size = new Size(card.Width - 28, 200),
            Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical,
            BackColor = COL_BG, ForeColor = COL_TEXT_DIM, Font = new Font("Consolas", 8.5f), BorderStyle = BorderStyle.FixedSingle
        };
        card.Controls.Add(logBox);

        Button savePlanBtn = new Button
        {
            Text = "حفظ الخطة (plan.json)", Location = new Point(14, card.Bottom - 44), Size = new Size(160, 30),
            FlatStyle = FlatStyle.Flat, BackColor = COL_SURFACE, ForeColor = COL_TEXT,
            FlatAppearance = { BorderSize = 0, MouseOverBackColor = COL_BORDER }, Cursor = Cursors.Hand
        };
        savePlanBtn.Click += delegate(object s, EventArgs e) { SavePlan(); MessageBox.Show("تم حفظ الخطة في plan.json", AppName, MessageBoxButtons.OK, MessageBoxIcon.Information); };
        card.Controls.Add(savePlanBtn);

        content.Controls.Add(card);
        return content;
    }

    private static Panel MakeCard(string title, string subtitle, bool withCheckbox)
    {
        Panel card = new Panel { Size = new Size(820, withCheckbox ? 120 : 80), BackColor = COL_SURFACE, Margin = new Padding(0, 0, 0, 12) };
        Control ctrl;
        if (withCheckbox)
        {
            CheckBox cb = new CheckBox();
            cb.Text = title;
            cb.Location = new Point(14, 12);
            cb.AutoSize = true;
            cb.Font = new Font("Segoe UI", 10.5f, FontStyle.Bold);
            cb.ForeColor = COL_TEXT;
            cb.BackColor = Color.Transparent;
            ctrl = cb;
        }
        else
        {
            Label lb = new Label();
            lb.Text = title;
            lb.Location = new Point(14, 10);
            lb.AutoSize = true;
            lb.Font = new Font("Segoe UI", 10.5f, FontStyle.Bold);
            lb.ForeColor = COL_TEXT;
            lb.BackColor = Color.Transparent;
            ctrl = lb;
        }
        card.Controls.Add(ctrl);
        Label sub = new Label
        {
            Text = subtitle, Location = new Point(14, withCheckbox ? 38 : 34), AutoSize = true,
            Font = new Font("Segoe UI", 8.5f), ForeColor = COL_TEXT_DIM, BackColor = Color.Transparent
        };
        card.Controls.Add(sub);
        return card;
    }

    private static Label MakeInfoLabel(string text)
    {
        return new Label
        {
            Text = text, AutoSize = true, Font = new Font("Segoe UI", 8f),
            ForeColor = COL_WARNING, BackColor = Color.Transparent
        };
    }

    // ================= Plan =================
    private static void SavePlan()
    {
        StringBuilder sb = new StringBuilder();
        sb.AppendLine("{");
        sb.AppendLine("  \"platform\": " + platformChecked.ToString().ToLower() + ",");
        sb.AppendLine("  \"writeMode\": \"" + writeMode + "\",");
        sb.AppendLine("  \"configureClients\": " + configureClients.ToString().ToLower() + ",");
        sb.AppendLine("  \"createShortcut\": " + createShortcut.ToString().ToLower() + ",");
        sb.AppendLine("  \"hosts\": {");
        bool first = true;
        foreach (KeyValuePair<string, bool> kv in hostChecked)
        {
            HashSet<string> vers = hostVersions[kv.Key];
            if (!kv.Value && (vers == null || vers.Count == 0)) continue;
            if (!first) sb.AppendLine(",");
            first = false;
            sb.Append("    \"" + kv.Key + "\": { \"checked\": " + kv.Value.ToString().ToLower() + ", \"versions\": [");
            bool vfirst = true;
            foreach (string v in vers)
            {
                if (!vfirst) sb.Append(", ");
                sb.Append("\"" + v + "\"");
                vfirst = false;
            }
            sb.Append("] }}");
        }
        sb.AppendLine();
        sb.AppendLine("  }");
        sb.AppendLine("}");
        string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string planPath = Path.Combine(dir, "plan.json");
        File.WriteAllText(planPath, sb.ToString(), Encoding.UTF8);
    }

    // ================= Engine =================
    private static int RunEngine(bool quiet, bool skipVerify)
    {
        SavePlan();

        string stubDir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PINNACLE", "AllInOne");

        // Extract payload
        string temp = Path.Combine(Path.GetTempPath(), "pinnacle-sfx-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(temp);
        string sevenZip = Path.Combine(temp, "7za.exe");
        ExtractResource("SevenZip", sevenZip);

        string self = Assembly.GetExecutingAssembly().Location;
        long archiveLength;
        using (FileStream input = File.OpenRead(self))
        {
            input.Seek(-8, SeekOrigin.End);
            byte[] trailer = new byte[8];
            ReadExactly(input, trailer, 8);
            archiveLength = BitConverter.ToInt64(trailer, 0);
        }
        long fileLength = new FileInfo(self).Length;
        long archiveStart = fileLength - 8 - archiveLength;
        if (archiveLength <= 0 || archiveStart <= 0)
            throw new InvalidDataException("The installer payload is damaged.");

        string archive = Path.Combine(temp, "payload.7z");
        using (FileStream input = File.OpenRead(self))
        using (FileStream output = File.Create(archive))
        {
            input.Seek(archiveStart, SeekOrigin.Begin);
            CopyBytes(input, output, archiveLength);
        }

        Directory.CreateDirectory(root);
        int exit = Run(sevenZip, "x \"" + archive + "\" -o\"" + root + "\" -y -aoa -bd -bso1 -bsp1", false);
        if (exit != 0) throw new InvalidOperationException("7-Zip extraction failed.");

        TryDelete(archive);
        TryDelete(sevenZip);
        TryDeleteDirectory(temp);

        // Run install.ps1 with plan
        string installer = Path.Combine(root, "install.ps1");
        if (!File.Exists(installer)) throw new FileNotFoundException("install.ps1 not found.", installer);

        string planPath = Path.Combine(stubDir, "plan.json");
        string installArgs = "-NoProfile -ExecutionPolicy Bypass -File \"" + installer + "\" -PlanFile \"" + planPath + "\"";
        if (skipVerify) installArgs += " -SkipVerify";

        int code = Run("powershell.exe", installArgs, false);
        if (code != 0)
        {
            MessageBox.Show("انتهى التثبيت برمز الخروج " + code + ".\nراجع السجل في %TEMP%\\pinnacle-ai-agent-install.log",
                AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        else
        {
            MessageBox.Show("اكتمل التثبيت بنجاح!", AppName, MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        if (!quiet) Pause();
        return code;
    }

    private static void ExtractResource(string name, string outPath)
    {
        using (Stream resource = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (resource == null) throw new InvalidOperationException("Embedded resource '" + name + "' is missing.");
            using (FileStream file = File.Create(outPath))
            {
                resource.CopyTo(file);
            }
        }
    }

    private static int Run(string exe, string arguments, bool shell)
    {
        ProcessStartInfo info = new ProcessStartInfo(exe, arguments) { UseShellExecute = shell };
        if (!shell)
        {
            info.CreateNoWindow = true;
            info.RedirectStandardOutput = true;
            info.RedirectStandardError = true;
        }
        using (Process process = Process.Start(info))
        {
            if (!shell)
            {
                process.OutputDataReceived += delegate(object s, DataReceivedEventArgs e)
                { if (!string.IsNullOrEmpty(e.Data)) Console.WriteLine(e.Data); };
                process.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e)
                { if (!string.IsNullOrEmpty(e.Data)) Console.WriteLine(e.Data); };
                process.BeginOutputReadLine();
                process.BeginErrorReadLine();
            }
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    private static void ReadExactly(Stream stream, byte[] buffer, int count)
    {
        int offset = 0;
        while (offset < count)
        {
            int read = stream.Read(buffer, offset, count - offset);
            if (read <= 0) throw new EndOfStreamException();
            offset += read;
        }
    }

    private static void CopyBytes(Stream input, Stream output, long count)
    {
        byte[] buffer = new byte[1024 * 1024];
        long remaining = count;
        while (remaining > 0)
        {
            int read = input.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
            if (read <= 0) throw new EndOfStreamException();
            output.Write(buffer, 0, read);
            remaining -= read;
        }
    }

    private static void Pause()
    {
        Console.WriteLine();
        Console.Write("اضغط Enter لإغلاق النافذة... ");
        try { Console.ReadLine(); } catch { }
    }

    private static void TryDelete(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }
    private static void TryDeleteDirectory(string path)
    {
        try { if (Directory.Exists(path)) Directory.Delete(path, true); } catch { }
    }
}
