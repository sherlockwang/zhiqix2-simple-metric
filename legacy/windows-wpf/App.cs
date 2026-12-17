using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using Windows.Devices.Bluetooth;

namespace TrainerPower
{
    internal static class Program
    {
        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hwnd);

        [STAThread]
        private static void Main()
        {
            bool first;
            using (var mutex = new Mutex(true, @"Local\TrainerPower.X2", out first))
            {
                if (!first)
                {
                    using (var self = Process.GetCurrentProcess())
                    foreach (var process in Process.GetProcessesByName(self.ProcessName))
                    using (process)
                        if (process.Id != self.Id && process.MainWindowHandle != IntPtr.Zero)
                        { SetForegroundWindow(process.MainWindowHandle); break; }
                    return;
                }
                var app = new Application();
                using (var xaml = Assembly.GetExecutingAssembly().GetManifestResourceStream("Window.xaml"))
                {
                    var window = (Window)XamlReader.Load(xaml);
                    new Dashboard(window);
                    app.Run(window);
                }
            }
        }
    }

    internal static class Preference
    {
        private static readonly string DirectoryName = System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TrainerPower");
        private static readonly string FileName = System.IO.Path.Combine(DirectoryName, "device.txt");

        internal static Candidate Load()
        {
            try
            {
                var lines = File.ReadAllLines(FileName);
                ulong address;
                BluetoothAddressType type;
                if (lines.Length >= 3 && UInt64.TryParse(lines[0], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out address)
                    && address > 0 && address <= 0xffffffffffff && Enum.TryParse(lines[1], out type)
                    && Enum.IsDefined(typeof(BluetoothAddressType), type))
                    return new Candidate { Address = address, AddressType = type, Name = lines[2], Cycling = true };
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            return null;
        }
        internal static void Save(Candidate candidate)
        {
            try
            {
                Directory.CreateDirectory(DirectoryName);
                string temp = FileName + ".tmp";
                File.WriteAllLines(temp, new [] { candidate.Address.ToString("X"), candidate.AddressType.ToString(), candidate.Name ?? "" });
                if (File.Exists(FileName)) File.Replace(temp, FileName, null);
                else File.Move(temp, FileName);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    internal sealed class Dashboard
    {
        private static bool IsX2(Candidate candidate)
        {
            return candidate.Name != null && candidate.Name.StartsWith("Think X2", StringComparison.OrdinalIgnoreCase);
        }
        private readonly Window window;
        private readonly TextBlock value, status, scanHint;
        private readonly TextBlock speedText, loadText, loadLabel, loadUnit;
        private readonly Border gradePanel;
        private readonly TextBox gradeInput;
        private readonly Button gradeApply;
        private readonly TextBlock gradeHint;
        private bool gradeBusy;
        private string gradeMessage;
        private readonly Button deviceButton, connect;
        private readonly Border picker;
        private readonly Ellipse statusDot;
        private readonly ListBox devices;
        private readonly CheckBox showAll;
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private readonly DispatcherTimer timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        private readonly Dictionary<ulong,Candidate> nearby = new Dictionary<ulong,Candidate>();
        private Candidate target;
        private Discovery scanner;
        private TrainerConnection link;
        private CancellationTokenSource scanCancel, linkCancel;
        private bool ready, closing, paused;
        private long retryAt, scanStarted, lastCps = -10000;
        private readonly Reading power = new Reading(), speed = new Reading(),
                                 grade = new Reading(), resistance = new Reading();
        private static readonly Brush Live = new SolidColorBrush(Color.FromRgb(0xC8,0xF6,0x82));
        private static readonly Brush Waiting = new SolidColorBrush(Color.FromRgb(0xE0,0xBD,0x75));
        private static readonly Brush Inactive = new SolidColorBrush(Color.FromRgb(0x91,0x9F,0x94));

        private sealed class Reading
        {
            internal double Value;
            internal long Time = -1;
            internal bool Fresh(long now) { return Time >= 0 && now - Time < 5000; }
            internal void Set(double value, long now) { Value = value; Time = now; }
        }

        internal Dashboard(Window view)
        {
            window = view;
            value = Get<TextBlock>("Value"); status = Get<TextBlock>("StatusText");
            speedText = Get<TextBlock>("SpeedValue"); loadText = Get<TextBlock>("LoadValue");
            loadLabel = Get<TextBlock>("LoadLabel"); loadUnit = Get<TextBlock>("LoadUnit");
            gradePanel = Get<Border>("GradePanel"); gradeInput = Get<TextBox>("GradeInput");
            gradeApply = Get<Button>("ApplyGrade"); gradeHint = Get<TextBlock>("GradeHint");
            Get<Button>("SlopeButton").Click += (s,e) => ToggleGrade();
            gradeApply.Click += (s,e) => ApplyGrade();
            gradeInput.TextChanged += (s,e) => RefreshGrade();
            scanHint = Get<TextBlock>("ScanHint"); statusDot = Get<Ellipse>("StatusDot");
            picker = Get<Border>("Picker"); devices = Get<ListBox>("Devices");
            connect = Get<Button>("Connect"); deviceButton = Get<Button>("DeviceButton");
            showAll = Get<CheckBox>("ShowAll");
            deviceButton.Click += (s,e) => ShowPicker(!Choosing);
            Get<Button>("CloseButton").Click += (s,e) => window.Close();
            Get<Button>("Refresh").Click += (s,e) => { StopScan(); StartScan(); };
            showAll.Click += (s,e) => RefreshList();
            devices.SelectionChanged += (s,e) => connect.IsEnabled = devices.SelectedItem != null;
            devices.MouseDoubleClick += (s,e) => Choose();
            connect.Click += (s,e) => Choose();
            window.PreviewKeyDown += (s,e) => {
                if (e.Key == Key.Escape && Choosing) { ShowPicker(false); e.Handled = true; }
                if (e.Key == Key.Escape && gradePanel.IsVisible) { ToggleGrade(); e.Handled = true; }
                if (e.Key == Key.Enter && gradeInput.IsKeyboardFocused) { if (gradeApply.IsEnabled) ApplyGrade(); e.Handled = true; }
                if (e.Key == Key.Enter && devices.IsKeyboardFocusWithin) { Choose(); e.Handled = true; }
            };
            Get<Grid>("Header").MouseLeftButtonDown += Drag;
            Get<StackPanel>("Readout").MouseLeftButtonDown += Drag;
            Get<Grid>("Metrics").MouseLeftButtonDown += Drag;
            var area = SystemParameters.WorkArea;
            window.Left = Math.Max(area.Left, area.Right - window.Width - 28);
            window.Top = area.Top + 32;
            window.Loaded += (s,e) => {
                target = Preference.Load();
                timer.Tick += (sender,args) => Tick();
                timer.Start();
                if (target != null) ConnectTo(target); else ShowPicker(true);
            };
            window.Closed += (s,e) => { closing = true; timer.Stop(); StopScan(); DropLink(); };
        }

        private T Get<T>(string name) where T : class { return (T)window.FindName(name); }
        private bool Choosing { get { return picker.Visibility == Visibility.Visible; } }
        private void Drag(object sender, MouseButtonEventArgs e)
        {
            if (e.LeftButton == MouseButtonState.Pressed) window.DragMove();
        }
        private void Post(Action action)
        {
            if (!window.Dispatcher.HasShutdownStarted)
                window.Dispatcher.BeginInvoke(DispatcherPriority.Normal, action);
        }
        private void State(string text, Brush color)
        {
            if (status.Text == text && statusDot.Fill == color) return;
            status.Text = text;
            statusDot.Fill = color;
            deviceButton.ToolTip = text + "\n点击选择或重新连接设备";
        }

        private void ShowPicker(bool open)
        {
            picker.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
            if (open)
            {
                gradePanel.Visibility = Visibility.Collapsed;
                StartScan();
                FitWindow();
                devices.Focus();
            }
            else if (link != null) StopScan();
            else { paused = false; Tick(); }
        }
        private void FitWindow()
        {
            window.UpdateLayout();
            var monitor = System.Windows.Forms.Screen.FromHandle(new System.Windows.Interop.WindowInteropHelper(window).Handle);
            var bottom = window.PointFromScreen(new Point(0, monitor.WorkingArea.Bottom)).Y;
            if (window.ActualHeight > bottom) window.Top -= window.ActualHeight - bottom + 4;
        }
        private void ToggleGrade()
        {
            if (gradePanel.Visibility == Visibility.Visible) { gradePanel.Visibility = Visibility.Collapsed; return; }
            if (Choosing) ShowPicker(false);
            gradePanel.Visibility = Visibility.Visible;
            RefreshGrade();
            FitWindow();
            gradeInput.Focus();
            gradeInput.SelectAll();
        }
        private bool ReadGrade(out decimal percent)
        {
            return Decimal.TryParse(gradeInput.Text.Trim(), NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint,
                CultureInfo.InvariantCulture, out percent) && percent >= -200 && percent <= 200 && Decimal.Round(percent,2) == percent;
        }
        private void RefreshGrade()
        {
            if (gradePanel.Visibility != Visibility.Visible) return;
            var control = link == null ? null : link.Grade;
            decimal percent;
            bool valid = ReadGrade(out percent);
            bool usable = ready && control != null && control.SimulationSupported != false;
            gradeApply.IsEnabled = usable && valid && !gradeBusy;
            gradeInput.IsEnabled = !gradeBusy;
            if (!ready) gradeHint.Text = "等待骑行台连接";
            else if (control == null) gradeHint.Text = "设备没有可用的 FE-C 坡度控制通道";
            else if (control.SimulationSupported == false) gradeHint.Text = "设备上报不支持模拟坡度";
            else if (!valid) gradeHint.Text = "请输入 −200 到 200 之间的数，最多两位小数";
            else if (gradeMessage != null) gradeHint.Text = gradeMessage;
            else gradeHint.Text = control.SimulationSupported == true ? "骑行台支持模拟坡度" : "已连接控制通道，尚未收到能力回报";
        }
        private async void ApplyGrade()
        {
            decimal percent;
            var current = link;
            if (!ready || current == null || current.Grade == null || gradeBusy || !ReadGrade(out percent)) return;
            gradeBusy = true;
            gradeMessage = "正在发送 " + percent.ToString("0.##") + "%…";
            RefreshGrade();
            try
            {
                string result = await current.Grade.Apply(percent, linkCancel.Token);
                if (current == link) gradeMessage = result;
            }
            catch (OperationCanceledException) { }
            catch (Exception ex) { if (current == link) gradeMessage = ex.Message; }
            finally { if (current == link) { gradeBusy = false; RefreshGrade(); } }
        }
        private void Choose()
        {
            var selected = devices.SelectedItem as Candidate;
            if (selected == null) return;
            picker.Visibility = Visibility.Collapsed;
            ConnectTo(selected);
        }

        private async void StartScan()
        {
            if (closing || scanner != null) return;
            nearby.Clear();
            RefreshList();
            paused = false;
            scanStarted = clock.ElapsedMilliseconds;
            var scan = scanner = new Discovery();
            scanCancel = new CancellationTokenSource();
            scan.Seen += candidate => Post(() => { if (scanner == scan) Seen(candidate); });
            scan.Failed += message => Post(() => { if (scanner == scan) ScanError(message); });
            try { await scan.Start(scanCancel.Token); }
            catch (OperationCanceledException) { }
            catch (Exception ex) { if (scan == scanner) ScanError(ex.Message); }
        }
        private void ScanError(string message)
        {
            StopScan();
            paused = true;
            scanHint.Text = message + " · 可重新扫描";
            if (link == null) State(message, Waiting);
        }
        private void StopScan()
        {
            var old = scanner;
            scanner = null;
            if (scanCancel != null) { scanCancel.Cancel(); scanCancel.Dispose(); scanCancel = null; }
            if (old != null) old.Dispose();
        }
        private void Seen(Candidate candidate)
        {
            Candidate old;
            if (!nearby.TryGetValue(candidate.Address, out old))
            {
                old = candidate;
                nearby.Add(old.Address, old);
                RefreshList();
            }
            else if ((!String.IsNullOrWhiteSpace(candidate.Name) && old.Name != candidate.Name) || (candidate.Cycling && !old.Cycling))
            {
                if (!String.IsNullOrWhiteSpace(candidate.Name)) old.Name = candidate.Name;
                old.Cycling |= candidate.Cycling;
                RefreshList();
            }
            if (!Choosing && link == null && target != null && clock.ElapsedMilliseconds >= retryAt &&
                (old.Address == target.Address || (!String.IsNullOrEmpty(target.Name) && old.Name == target.Name)))
                ConnectTo(old);
        }
        private void RefreshList()
        {
            var selected = devices.SelectedItem as Candidate;
            var list = nearby.Values.Where(x => x.Cycling || IsX2(x) || showAll.IsChecked == true)
                .OrderByDescending(IsX2).ThenByDescending(x => x.Cycling)
                .ThenBy(x => x.DisplayName).ToList();
            if (link != null && target != null && !list.Any(x => x.Address == target.Address))
                list.Insert(0, target);
            devices.ItemsSource = list;
            devices.SelectedItem = selected != null && list.Contains(selected) ? selected : list.FirstOrDefault();
            scanHint.Text = list.Count > 0 ? "选择你的设备后连接" : "正在扫描… 踩几圈唤醒骑行台";
        }
        private void DropLink()
        {
            var old = link;
            link = null; ready = false;
            gradeBusy = false; gradeMessage = null; gradeInput.Text = "0"; RefreshGrade();
            if (linkCancel != null) { linkCancel.Cancel(); linkCancel.Dispose(); linkCancel = null; }
            if (old != null) old.Dispose();
            lastCps = -10000;
            power.Time = speed.Time = grade.Time = resistance.Time = -1;
            Render(clock.ElapsedMilliseconds);
        }

        private void Render(long now)
        {
            bool hasPower = power.Fresh(now), hasSpeed = speed.Fresh(now);
            value.Text = hasPower ? power.Value.ToString("0", CultureInfo.InvariantCulture) : "—";
            speedText.Text = hasSpeed ? speed.Value.ToString("0.0", CultureInfo.InvariantCulture) : "—";
            string label, unit, hint;
            double? load = null;
            if (grade.Fresh(now))
            {
                label = "坡度"; unit = "%"; hint = "骑行台上报的坡度";
                load = grade.Value;
            }
            else if (resistance.Fresh(now))
            {
                label = "阻力等级"; unit = ""; hint = "骑行台上报的阻力等级";
                load = resistance.Value;
            }
            else
            {
                label = "等效阻力"; unit = "N";
                hint = "按功率 ÷ 速度估算的力。速度低于 1 km/h 或数据不同步时显示 —。";
                if (hasPower && hasSpeed && power.Value >= 0 && speed.Value >= 1 &&
                    Math.Abs(power.Time - speed.Time) <= 2000)
                    load = power.Value * 3.6 / speed.Value;
            }
            loadLabel.Text = label; loadUnit.Text = unit;
            ((FrameworkElement)loadLabel.Parent).ToolTip = hint;
            loadText.Text = load.HasValue ? load.Value.ToString(unit == "" ? "0" : "0.0", CultureInfo.InvariantCulture) : "—";
            if (link != null && (hasSpeed || hasPower)) State(target.DisplayName, Live);
            else if (ready) State("已连接 · 等待骑行数据", Waiting);
        }

        private void Update(Guid id, Sample sample, long now)
        {
            if (sample.Watts.HasValue && (id == Profile.Measurement || now - lastCps >= 2500))
            {
                if (id == Profile.Measurement) lastCps = now;
                power.Set(sample.Watts.Value, now);
            }
            if (sample.SpeedKph.HasValue) speed.Set(sample.SpeedKph.Value, now);
            if (sample.GradePercent.HasValue) grade.Set(sample.GradePercent.Value, now);
            if (sample.ResistanceLevel.HasValue) resistance.Set(sample.ResistanceLevel.Value, now);
            Render(now);
        }

        private async void ConnectTo(Candidate candidate)
        {
            StopScan(); DropLink();
            target = candidate; paused = false;
            State("正在连接 " + candidate.DisplayName, Waiting);
            var current = link = new TrainerConnection();
            linkCancel = new CancellationTokenSource();
            current.Received += (id,sample) => Post(() => {
                if (current == link) Update(id, sample, clock.ElapsedMilliseconds);
            });
            current.Lost += () => Post(() => { if (current == link) Retry("已断开 · 正在重连"); });
            try
            {
                await current.Open(candidate, linkCancel.Token);
                if (current != link) return;
                ready = true;
                Preference.Save(candidate);
                Render(clock.ElapsedMilliseconds);
            }
            catch (OperationCanceledException) { if (current == link) Retry("连接中断 · 正在重试"); }
            catch (Exception ex) { if (current == link) Retry(ex.Message); }
        }
        private void Retry(string reason)
        {
            DropLink();
            State(reason, Waiting);
            retryAt = clock.ElapsedMilliseconds + 8000;
            StartScan();
        }
        private void Tick()
        {
            if (closing) return;
            long now = clock.ElapsedMilliseconds;
            if (link != null) Render(now);
            RefreshGrade();
            if (link != null || Choosing || paused) return;
            if (target != null && now >= retryAt + 4000)
                ConnectTo(target);
            else if (scanner == null) StartScan();
            else if (target == null && now - scanStarted > 12000)
                State("点击选择骑行台", Inactive);
        }
    }
}
