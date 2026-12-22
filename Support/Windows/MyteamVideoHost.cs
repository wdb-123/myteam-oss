// Visible, on-demand loopback host. The existing VNC server authenticates every session.
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

class MyteamVideoHost : Form {
    readonly Label status = new Label();
    readonly object gate = new object();
    volatile bool closing;
    Process encoder;
    TcpClient channel;
    readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 5901);

    [STAThread]
    static void Main() {
        Application.EnableVisualStyles();
        using (var host = new MyteamVideoHost()) Application.Run(host);
    }

    MyteamVideoHost() {
        Text = "Myteam | Windows 桌面共享";
        ClientSize = new Size(390, 136);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        status.SetBounds(16, 16, 360, 64);
        Controls.Add(status);
        var stop = new Button {Text = "停止共享并退出"};
        stop.SetBounds(16, 90, 190, 32);
        stop.Click += (s,e) => Close();
        Controls.Add(stop);
        Shown += (s,e) => {
            SystemEvents.SessionSwitch += Switched;
            new Thread(Serve) { IsBackground = true }.Start();
        };
        FormClosing += (s,e) => {
            closing = true;
            SystemEvents.SessionSwitch -= Switched;
            lock (gate) {
                if (encoder != null && !encoder.HasExited) encoder.Kill();
                if (channel != null) channel.Close();
                listener.Stop();
            }
        };
    }

    void Switched(object sender, SessionSwitchEventArgs e) {
        if (e.Reason == SessionSwitchReason.SessionLock ||
            e.Reason == SessionSwitchReason.SessionLogoff ||
            e.Reason == SessionSwitchReason.ConsoleDisconnect) Close();
    }

    void Report(string text) {
        if (!closing && IsHandleCreated)
            BeginInvoke((Action)(() => { status.Text = text; Text = "Myteam | " + text.Split('\n')[0]; }));
    }

    static byte[] Read(Stream s, int count) {
        byte[] b = new byte[count];
        for (int offset = 0; offset < count;) {
            int n = s.Read(b, offset, count - offset);
            if (n <= 0) throw new EndOfStreamException();
            offset += n;
        }
        return b;
    }

    static byte[] Pass(Stream from, Stream to, int length) {
        byte[] b = Read(from, length);
        to.Write(b, 0, length);
        to.Flush();
        return b;
    }

    static void Require(bool ok) { if (!ok) throw new InvalidDataException(); }

    // Only RFB 3.8, shared sessions and classic VNC auth. TightVNC verifies the challenge.
    static void Authenticate(Stream vnc, Stream input) {
        var output = input;
        Require(Encoding.ASCII.GetString(Pass(vnc, output, 12)) == "RFB 003.008\n");
        Require(Encoding.ASCII.GetString(Pass(input, vnc, 12)) == "RFB 003.008\n");
        int count = Pass(vnc, output, 1)[0];
        Require(count > 0 && Array.IndexOf(Pass(vnc, output, count), (byte)2) >= 0);
        Require(Pass(input, vnc, 1)[0] == 2);
        Pass(vnc, output, 16);
        Pass(input, vnc, 16);
        Require(BitConverter.ToUInt32(Pass(vnc, output, 4), 0) == 0);
        Require(input.ReadByte() == 1);
        vnc.WriteByte(1);
        byte[] init = Read(vnc, 24);
        int nameSize = IPAddress.NetworkToHostOrder(BitConverter.ToInt32(init, 20));
        Require(nameSize >= 0 && nameSize <= 1048576);
        Read(vnc, nameSize);
        byte[] name = Encoding.ASCII.GetBytes("MyteamVideo/2");
        output.Write(init, 0, 20);
        output.Write(BitConverter.GetBytes(IPAddress.HostToNetworkOrder(name.Length)), 0, 4);
        output.Write(name, 0, name.Length);
    }

    // Negotiate only after TightVNC authentication. Legacy clients wait for FLV.
    static int Configure(TcpClient client, Stream link, out bool localPointer) {
        localPointer = false;
        if (!client.Client.Poll(750000, SelectMode.SelectRead)) return 24;
        byte[] hello = Read(link, 2);
        Require(hello[0] == 251 && hello[1] == 2);
        link.Write(Encoding.ASCII.GetBytes("MTV2"), 0, 4);
        link.Write(new byte[131072], 0, 131072);
        byte[] profile = Read(link, 2);
        Require(profile[0] == 8 || profile[0] == 14 || profile[0] == 24);
        Require(profile[1] <= 1);
        localPointer = profile[1] == 1;
        return profile[0];
    }

    void Watch(Action work, TcpClient client) {
        var worker = new Thread(delegate() {
            try { work(); } catch (IOException) {} catch (ObjectDisposedException) {}
            finally {
                client.Close();
                // No fresh DXGI surface may arrive on a static desktop. Unblock CopyTo on disconnect.
                lock (gate) {
                    if (channel == client && encoder != null && !encoder.HasExited) encoder.Kill();
                }
            }
        }) { IsBackground = true };
        worker.Start();
    }

    void StreamDesktop(TcpClient client) {
        using (var tcp = new TcpClient()) {
            tcp.Connect(IPAddress.Loopback, 5900);
            tcp.NoDelay = client.NoDelay = true;
            client.SendBufferSize = 131072;
            client.SendTimeout = 4000;
            tcp.ReceiveTimeout = client.ReceiveTimeout = 12000;
            var vnc = tcp.GetStream();
            var link = client.GetStream();
            Authenticate(vnc, link);
            bool localPointer;
            int bitrate = Configure(client, link, out localPointer);
            int fps = bitrate == 8 ? 60 : (localPointer || bitrate == 14) ? 90 : 165;
            int buffer = (bitrate * 1000 + fps - 1) / fps;
            tcp.ReceiveTimeout = client.ReceiveTimeout = 0;
            Watch(delegate {
                while (true) {
                    int type = link.ReadByte();
                    if (type != 4 && type != 5) return;
                    byte[] rest = Read(link, type == 4 ? 7 : 5);
                    byte[] packet = new byte[rest.Length+1];
                    packet[0] = (byte)type;
                    rest.CopyTo(packet, 1);
                    vnc.Write(packet, 0, packet.Length);
                }
            }, client);
            Watch(delegate {
                byte[] discard = new byte[8192];
                while (vnc.Read(discard, 0, discard.Length) > 0) {}
            }, client);

            Report("正在共享桌面 · H.264 · " + bitrate + " Mbps\n已通过 VNC 认证，远端可接管键鼠。");
            using (var ff = new Process()) {
                ff.StartInfo = new ProcessStartInfo {
                    FileName = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "ffmpeg.exe"),
                    Arguments = "-nostdin -hide_banner -loglevel error -filter_complex_threads 1 " +
                        "-filter_complex ddagrab=framerate=" + fps + ":draw_mouse=" + (localPointer ? "0" : "1") +
                        ":dup_frames=0 -an -c:v h264_nvenc " +
                        "-preset p1 -tune ull -zerolatency 1 -delay 0 -rc-lookahead 0 -bf 0 -g 120 " +
                        "-rc cbr -b:v " + bitrate + "M -maxrate " + bitrate + "M -bufsize " + buffer + "k -fps_mode passthrough " +
                        "-flush_packets 1 -flvflags no_duration_filesize -f flv pipe:1",
                    UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true
                };
                lock (gate) {
                    if (closing) return;
                    ff.Start();
                    encoder = ff;
                }
                try {
                    ff.ErrorDataReceived += (s,e) => {
                        if (!String.IsNullOrEmpty(e.Data)) Report("编码器提示\n"+e.Data);
                    };
                    ff.BeginErrorReadLine();
                    ff.StandardOutput.BaseStream.CopyTo(link, 65536);
                } finally {
                    lock (gate) {
                        encoder = null;
                        if (!ff.HasExited) ff.Kill();
                    }
                }
            }
        }
    }

    void Serve() {
        try {
            listener.ExclusiveAddressUse = true;
            listener.Start(1);
            while (!closing) {
                Report("等待 Myteam 连接\n仅监听本机 127.0.0.1:5901 · SSH + VNC 认证");
                using (var client = listener.AcceptTcpClient()) {
                    lock (gate) { if (closing) return; channel = client; }
                    try {
                        if (Screen.AllScreens.Length == 1) StreamDesktop(client);
                        else {
                            Report("请切到单屏，或改用 VNC，避免鼠标位置偏差。");
                            Thread.Sleep(3000);
                        }
                    } catch (IOException) {} catch (InvalidDataException) {} catch (SocketException) {} catch (ObjectDisposedException) {}
                    finally { lock (gate) { channel = null; } }
                }
            }
        } catch (Exception e) {
            if (!closing) Report("共享已停止\n" + e.Message);
        } finally { listener.Stop(); }
    }
}
