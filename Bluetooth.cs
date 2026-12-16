using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Devices.Radios;
using Windows.Foundation;
using Windows.Storage.Streams;

namespace TrainerPower
{
    internal sealed class Sample
    {
        internal int? Watts;
        internal double? SpeedKph;
        internal double? GradePercent;
        internal int? ResistanceLevel;
    }

    internal static class Profile
    {
        internal static readonly Guid CyclingPower = Uuid("1818");
        internal static readonly Guid FitnessMachine = Uuid("1826");
        internal static readonly Guid Measurement = Uuid("2a63");
        internal static readonly Guid IndoorBike = Uuid("2ad2");
        internal static readonly Guid FecService = new Guid("6e40fec1-b5a3-f393-e0a9-e50e24dcca9e");
        internal static readonly Guid FecData = new Guid("6e40fec2-b5a3-f393-e0a9-e50e24dcca9e");

        private static Guid Uuid(string shortId)
        {
            return new Guid("0000" + shortId + "-0000-1000-8000-00805f9b34fb");
        }

        private static int UInt16(byte[] packet, int offset)
        {
            return packet[offset] | (packet[offset + 1] << 8);
        }

        internal static Sample Decode(Guid characteristic, byte[] packet)
        {
            if (characteristic == FecData) return DecodeFec(packet);
            if (packet.Length < 2) return null;
            var sample = new Sample();
            if (characteristic == Measurement)
            {
                if (packet.Length < 4) return null;
                sample.Watts = (short)UInt16(packet, 2);
                return sample;
            }
            if (characteristic != IndoorBike) return null;
            int flags = UInt16(packet, 0);
            int offset = 2;
            if ((flags & 1) == 0)
            {
                if (packet.Length < offset + 2) return null;
                sample.SpeedKph = UInt16(packet, offset) / 100.0;
                offset += 2;
            }
            if ((flags & 2) != 0) offset += 2; // Average speed
            if ((flags & 4) != 0) offset += 2; // Instantaneous cadence
            if ((flags & 8) != 0) offset += 2; // Average cadence
            if ((flags & 16) != 0) offset += 3; // Total distance
            if ((flags & 32) != 0)
            {
                if (packet.Length < offset + 2) return null;
                sample.ResistanceLevel = (short)UInt16(packet, offset);
                offset += 2;
            }
            if ((flags & 64) != 0)
            {
                if (packet.Length < offset + 2) return null;
                sample.Watts = (short)UInt16(packet, offset);
            }
            return packet.Length >= offset ? sample : null;
        }

        internal static bool ValidFec(byte[] packet)
        {
            if (packet.Length != 13 || packet[0] != 0xa4 || packet[1] != 9 ||
                (packet[2] != 0x4e && packet[2] != 0x4f)) return false;
            byte checksum = 0;
            foreach (byte b in packet) checksum ^= b;
            return checksum == 0;
        }
        private static Sample DecodeFec(byte[] packet)
        {
            // The X2 transports one ANT+ FE-C data page per BLE notification.
            if (!ValidFec(packet)) return null;
            var sample = new Sample();
            switch (packet[4])
            {
                case 16: // General FE data, speed in mm/s.
                    int speed = UInt16(packet, 8);
                    if (speed != 0xffff) sample.SpeedKph = speed * 0.0036;
                    break;
                case 17: // General settings, incline in 0.01% and unitless resistance level.
                    int incline = (short)UInt16(packet, 8);
                    if (incline >= -10000 && incline <= 10000) sample.GradePercent = incline / 100.0;
                    if (packet[10] != 0xff) sample.ResistanceLevel = packet[10];
                    break;
                case 25: // Trainer data, instantaneous power occupies 12 bits.
                    int power = UInt16(packet, 9) & 0xfff;
                    if (power != 0xfff) sample.Watts = power;
                    break;
                default: return null;
            }
            return sample;
        }
    }

    // Bridge the Windows runtime async interfaces using only the in-box .NET Framework.
    internal static class WinAsync
    {
        internal static async Task<T> Read<T>(IAsyncOperation<T> op, CancellationToken token)
        {
            var task = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
            using (var deadline = CancellationTokenSource.CreateLinkedTokenSource(token))
            {
                deadline.CancelAfter(TimeSpan.FromSeconds(14));
                using (deadline.Token.Register(delegate {
                    if (task.TrySetCanceled()) { try { op.Cancel(); } catch { } }
                }))
                {
                    op.Completed = (finished, status) => {
                        try
                        {
                            T result = finished.GetResults();
                            if (!task.TrySetResult(result))
                            {
                                var abandoned = (object)result as IDisposable;
                                if (abandoned != null) abandoned.Dispose();
                                var services = (object)result as GattDeviceServicesResult;
                                if (services != null)
                                    foreach (var service in services.Services) service.Dispose();
                            }
                        }
                        catch (Exception ex) { task.TrySetException(ex); }
                        finally { try { finished.Close(); } catch { } }
                    };
                    try { return await task.Task; }
                    catch (OperationCanceledException)
                    {
                        token.ThrowIfCancellationRequested();
                        throw new TimeoutException("蓝牙连接超时");
                    }
                }
            }
        }
    }

    internal sealed class Candidate
    {
        internal ulong Address;
        internal BluetoothAddressType AddressType;
        internal string Name;
        internal bool Cycling;
        internal string DisplayName
        {
            get { return String.IsNullOrWhiteSpace(Name) ? "蓝牙设备 · " + (Address & 0xffffff).ToString("X6") : Name; }
        }
        public override string ToString() { return DisplayName; }
    }

    internal sealed class Discovery : IDisposable
    {
        private readonly BluetoothLEAdvertisementWatcher watcher = new BluetoothLEAdvertisementWatcher();
        internal event Action<Candidate> Seen;
        internal event Action<string> Failed;

        internal async Task Start(CancellationToken token)
        {
            var adapter = await WinAsync.Read(BluetoothAdapter.GetDefaultAsync(), token);
            if (adapter == null || !adapter.IsLowEnergySupported)
                throw new InvalidOperationException("未找到低功耗蓝牙适配器");
            var radio = await WinAsync.Read(adapter.GetRadioAsync(), token);
            if (radio != null && (radio.State == RadioState.Off || radio.State == RadioState.Disabled))
                throw new InvalidOperationException("请打开 Windows 蓝牙");
            token.ThrowIfCancellationRequested();
            watcher.ScanningMode = BluetoothLEScanningMode.Active;
            watcher.Received += OnReceived;
            watcher.Stopped += OnStopped;
            watcher.Start();
        }

        private void OnReceived(BluetoothLEAdvertisementWatcher sender, BluetoothLEAdvertisementReceivedEventArgs args)
        {
            var handler = Seen;
            if (handler == null) return;
            var adv = args.Advertisement;
            handler(new Candidate {
                Address = args.BluetoothAddress, AddressType = args.BluetoothAddressType,
                Name = adv.LocalName, Cycling = adv.ServiceUuids.Any(x => x == Profile.CyclingPower || x == Profile.FitnessMachine || x == Profile.FecService)
            });
        }
        private void OnStopped(BluetoothLEAdvertisementWatcher sender, BluetoothLEAdvertisementWatcherStoppedEventArgs args)
        {
            var handler = Failed;
            if (handler != null && args.Error != BluetoothError.Success)
                handler("蓝牙扫描中断 · 请检查蓝牙");
        }
        public void Dispose()
        {
            watcher.Received -= OnReceived;
            watcher.Stopped -= OnStopped;
            try { watcher.Stop(); } catch (InvalidOperationException) { }
        }
    }

    internal sealed class TrainerConnection : IDisposable
    {
        private BluetoothLEDevice device;
        private readonly List<GattDeviceService> services = new List<GattDeviceService>();
        private readonly List<GattCharacteristic> subscriptions = new List<GattCharacteristic>();
        internal event Action<Guid, Sample> Received;
        internal event Action Lost;
        internal GradeControl Grade { get { return gradeControl; } }
        private volatile GradeControl gradeControl;
        private bool disposed;

        internal async Task Open(Candidate trainer, CancellationToken token)
        {
            // All resource ownership changes resume on the UI dispatcher.
            var getDevice = trainer.AddressType == BluetoothAddressType.Unspecified
                ? BluetoothLEDevice.FromBluetoothAddressAsync(trainer.Address)
                : BluetoothLEDevice.FromBluetoothAddressAsync(trainer.Address, trainer.AddressType);
            var opened = await WinAsync.Read(getDevice, token);
            if (disposed) { if (opened != null) opened.Dispose(); throw new OperationCanceledException(); }
            device = opened;
            if (device == null) throw new InvalidOperationException("找不到设备 · 请踩动唤醒");
            var found = await WinAsync.Read(device.GetGattServicesAsync(BluetoothCacheMode.Uncached), token);
            if (disposed)
            {
                foreach (var service in found.Services) service.Dispose();
                throw new OperationCanceledException();
            }
            services.AddRange(found.Services);
            if (found.Status != GattCommunicationStatus.Success)
                throw new InvalidOperationException("连接失败 · 请断开 Zwift 后重试");
            var supported = services.Where(s => s.Uuid == Profile.CyclingPower || s.Uuid == Profile.FitnessMachine || s.Uuid == Profile.FecService)
                                    .OrderByDescending(s => s.Uuid == Profile.CyclingPower).ToList();
            if (supported.Count == 0) throw new InvalidOperationException("设备没有标准骑行功率服务");
            foreach (var service in supported)
            {
                try
                {
                    Guid id = service.Uuid == Profile.CyclingPower ? Profile.Measurement : Profile.IndoorBike;
                    if (service.Uuid == Profile.FecService) id = Profile.FecData;
                    var result = await WinAsync.Read(service.GetCharacteristicsForUuidAsync(id, BluetoothCacheMode.Uncached), token);
                    token.ThrowIfCancellationRequested();
                    if (result.Status != GattCommunicationStatus.Success) continue;
                    foreach (var c in result.Characteristics)
                    {
                        var props = c.CharacteristicProperties;
                        var mode = GattClientCharacteristicConfigurationDescriptorValue.Notify;
                        if ((props & GattCharacteristicProperties.Notify) == 0)
                        {
                            if ((props & GattCharacteristicProperties.Indicate) == 0) continue;
                            mode = GattClientCharacteristicConfigurationDescriptorValue.Indicate;
                        }
                        c.ValueChanged += OnValue;
                        subscriptions.Add(c);
                        try
                        {
                            var status = await WinAsync.Read(c.WriteClientCharacteristicConfigurationDescriptorAsync(mode), token);
                            token.ThrowIfCancellationRequested();
                            if (status == GattCommunicationStatus.Success) break;
                        }
                        catch
                        {
                            if (!disposed) { c.ValueChanged -= OnValue; subscriptions.Remove(c); }
                            throw;
                        }
                        c.ValueChanged -= OnValue;
                        subscriptions.Remove(c);
                    }
                    if (id == Profile.FecData && subscriptions.Any(c => c.Uuid == id))
                    {
                        var controls = await WinAsync.Read(service.GetCharacteristicsForUuidAsync(GradeControl.WriteId), token);
                        token.ThrowIfCancellationRequested();
                        var writer = controls.Characteristics.FirstOrDefault(c =>
                            (c.CharacteristicProperties & (GattCharacteristicProperties.Write | GattCharacteristicProperties.WriteWithoutResponse)) != 0);
                        if (writer != null)
                        {
                            gradeControl = new GradeControl(writer);
                            await gradeControl.QueryCapabilities(token);
                        }
                    }
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception) { token.ThrowIfCancellationRequested(); } // Try the other standard profile.
            }
            if (subscriptions.Count == 0) throw new InvalidOperationException("未订阅到功率 · 请检查设备连接");
            device.ConnectionStatusChanged += OnConnectionStatus;
            if (device.ConnectionStatus == BluetoothConnectionStatus.Disconnected)
                throw new InvalidOperationException("设备已断开 · 请踩动唤醒");
        }

        private void OnConnectionStatus(BluetoothLEDevice sender, object args)
        {
            var handler = Lost;
            if (handler != null && sender.ConnectionStatus == BluetoothConnectionStatus.Disconnected) handler();
        }
        private void OnValue(GattCharacteristic sender, GattValueChangedEventArgs args)
        {
            var handler = Received;
            if (handler == null) return;
            using (var reader = DataReader.FromBuffer(args.CharacteristicValue))
            {
                var packet = new byte[reader.UnconsumedBufferLength];
                reader.ReadBytes(packet);
                Guid id = sender.Uuid;
                var control = gradeControl;
                if (id == Profile.FecData && control != null && packet.Length > 4 &&
                    (packet[4] == 54 || packet[4] == 71) && Profile.ValidFec(packet))
                {
                    control.Observe(packet);
                    return;
                }
                var sample = Profile.Decode(id, packet);
                if (sample != null) handler(id, sample);
            }
        }
        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            gradeControl = null;
            Received = null;
            Lost = null;
            if (device != null) device.ConnectionStatusChanged -= OnConnectionStatus;
            foreach (var c in subscriptions) c.ValueChanged -= OnValue;
            subscriptions.Clear();
            foreach (var service in services) service.Dispose();
            services.Clear();
            if (device != null) device.Dispose();
        }
    }
}
