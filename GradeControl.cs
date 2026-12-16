using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;

namespace TrainerPower
{
    internal sealed class GradeControl
    {
        internal static readonly Guid WriteId = new Guid("6e40fec3-b5a3-f393-e0a9-e50e24dcca9e");
        private readonly GattCharacteristic writer;
        private readonly GattWriteOption option;
        private readonly object sync = new object();
        private volatile int capabilities = -1;
        private TaskCompletionSource<int> reply;
        private int requestedGrade, lastSequence = -1, previousSequence;

        internal GradeControl(GattCharacteristic characteristic)
        {
            writer = characteristic;
            option = (writer.CharacteristicProperties & GattCharacteristicProperties.Write) != 0
                ? GattWriteOption.WriteWithResponse : GattWriteOption.WriteWithoutResponse;
        }
        internal bool? SimulationSupported
        {
            get { int flags = capabilities; return flags < 0 ? (bool?)null : (flags & 4) != 0; }
        }
        private static byte[] Frame(params byte[] page)
        {
            var packet = new byte[13] {0xa4,9,0x4f,5,0,0,0,0,0,0,0,0,0};
            Array.Copy(page, 0, packet, 4, 8);
            for (int i = 0; i < 12; i++) packet[12] ^= packet[i];
            return packet;
        }
        private static byte[] RequestPage(byte page)
        {
            return Frame(70,255,255,255,255,1,page,1);
        }
        internal static byte[] TrackResistance(decimal percent)
        {
            if (percent < -200m || percent > 200m || Decimal.Round(percent, 2) != percent)
                throw new ArgumentOutOfRangeException("percent");
            int encoded = (int)((percent + 200m) * 100m);
            return Frame(51,255,255,255,255,(byte)(encoded & 255),(byte)(encoded >> 8),255);
        }
        private async Task Write(byte[] packet, CancellationToken token)
        {
            token.ThrowIfCancellationRequested();
            using (var data = new DataWriter())
            {
                data.WriteBytes(packet);
                var result = await WinAsync.Read(writer.WriteValueAsync(data.DetachBuffer(), option), token);
                if (result != GattCommunicationStatus.Success)
                    throw new IOException("蓝牙写入失败（" + result + "）");
            }
        }
        internal Task QueryCapabilities(CancellationToken token) { return Write(RequestPage(54), token); }

        // Called on the notification thread with an already validated ANT frame.
        internal void Observe(byte[] p)
        {
            if (p[4] == 54) { capabilities = p[11]; return; }
            if (p[4] != 71) return;
            lock (sync)
            {
                int sequence = p[6], status = p[7];
                lastSequence = sequence;
                if (reply == null || p[5] != 51 || sequence == previousSequence) return;
                // A passing status carries the requested track grade in the page-specific echo.
                if (status == 0 && (p[9] | (p[10] << 8)) != requestedGrade) return;
                if (status >= 0 && status <= 3) reply.TrySetResult(status);
            }
        }

        internal async Task<string> Apply(decimal percent, CancellationToken token)
        {
            if (SimulationSupported == false) throw new InvalidOperationException("设备上报不支持模拟坡度");
            byte[] packet = TrackResistance(percent);
            var answer = new TaskCompletionSource<int>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (sync)
            {
                if (reply != null) throw new InvalidOperationException("上一条设置仍在发送");
                requestedGrade = packet[9] | (packet[10] << 8);
                previousSequence = lastSequence;
                reply = answer;
            }
            try
            {
                await Write(packet, token);
                if (await Task.WhenAny(answer.Task, Task.Delay(500, token)) != answer.Task)
                {
                    token.ThrowIfCancellationRequested();
                    // Ask for command status once. Never resend the load-changing command on timeout.
                    try { await Write(RequestPage(71), token); }
                    catch (OperationCanceledException) { throw; }
                    catch (Exception) { /* The grade write was already delivered. */ }
                    await Task.WhenAny(answer.Task, Task.Delay(2200, token));
                }
                token.ThrowIfCancellationRequested();
                string grade = percent.ToString("0.##") + "%";
                if (!answer.Task.IsCompleted) return "已发送 " + grade + "，设备未回报结果";
                switch (await answer.Task)
                {
                    case 0: return "骑行台已确认 " + grade;
                    case 1: return "骑行台报告设置失败";
                    case 2: return "骑行台不支持这条坡度命令";
                    default: return "骑行台拒绝了这次设置";
                }
            }
            finally { lock (sync) { reply = null; } }
        }
    }
}
