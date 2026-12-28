import Foundation
import MyteamCore
import CryptoKit

/// The operating system a desktop card was paired as. Older cards decode as nil.
public enum DesktopOS: String, Codable, CaseIterable, Sendable {
    case mac = "macOS", windows = "Windows", linux = "Linux"
}

/// One-time pairing: the other person pastes a command that installs this Mac's restricted key
/// and prints a code derived from their SSH host key. No password is typed, stored or sent.
public enum DesktopPairing {
    public struct Key: Equatable, Sendable {
        public let blob: String
        /// Hex SHA-256 of the raw key. Linux host.py uses the same identifier for its grant file.
        public let id: String
    }

    public static func key(_ publicKey: String) throws -> Key {
        let parts = publicKey.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, parts[0] == "ssh-ed25519",
              let data = Data(base64Encoded: String(parts[1])), data.count == 51,
              data.base64EncodedString() == parts[1] else { throw ClientError("专用 SSH 公钥格式错误。") }
        return Key(blob: String(parts[1]), id: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    // MARK: Pairing code

    /// Twelve characters of the SSH SHA256 fingerprint, compared without case.
    public static func code(hostKeyBlob: String) -> String? {
        guard let data = Data(base64Encoded: hostKeyBlob), !data.isEmpty else { return nil }
        let fingerprint = Data(SHA256.hash(data: data)).base64EncodedString()
        return String(fingerprint.prefix(12)).uppercased()
    }

    public static func normalize(_ typed: String) -> String {
        String(typed.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "－" && $0 != "—" })
    }

    public static func display(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { start in
            let a = code.index(code.startIndex, offsetBy: start)
            return String(code[a..<code.index(a, offsetBy: min(4, code.count - start))])
        }.joined(separator: "-")
    }

    /// Picks the ed25519 line from `ssh-keyscan` output and returns the known_hosts line and its code.
    public static func scanned(_ output: String, host: String, port: Int) -> (line: String, code: String)? {
        let label = port == 22 ? host : "[\(host)]:\(port)"
        for row in output.split(whereSeparator: \.isNewline) where !row.hasPrefix("#") {
            let parts = row.split(separator: " ")
            guard parts.count >= 3, parts[1] == "ssh-ed25519", String(parts[0]) == label,
                  let code = code(hostKeyBlob: String(parts[2])) else { continue }
            return ("\(label) ssh-ed25519 \(parts[2])", code)
        }
        return nil
    }

    // MARK: Thumbnails

    public enum Thumbnail: Equatable, Sendable {
        case image(Data)
        /// macOS has not allowed screen recording for SSH sessions yet.
        case noScreen
        /// Linux needs the high-speed component, which already finds the unlocked Xorg session.
        case noComponent
        case offline
        case revoked
        case invalid
    }

    public static func thumbnail(_ output: Data) -> Thumbnail {
        let text = String(decoding: output, as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let first = lines.first else { return .invalid }
        switch first {
        case "MYTEAM-THUMB":
            guard let data = Data(base64Encoded: lines.dropFirst().joined()), data.count > 3,
                  data.prefix(3) == Data([0xff, 0xd8, 0xff]) else { return .invalid }
            return .image(data)
        case "MYTEAM-NOSCREEN": return .noScreen
        case "MYTEAM-NOCOMPONENT", "MYTEAM-MISSING": return .noComponent
        case "MYTEAM-OFFLINE", "MYTEAM-NOSESSION", "MYTEAM-WAYLAND": return .offline
        case "MYTEAM-REVOKED": return .revoked
        default: return .invalid
        }
    }

    // MARK: Commands for the other computer

    /// Remote command for password pairing: the script itself arrives on stdin.
    public static func runner(for os: DesktopOS) -> String {
        guard os == .windows else { return "sh -s" }
        // An encoded bootstrap reads the same way from cmd.exe and from a PowerShell default shell.
        let bootstrap = "[Console]::InputEncoding=[Text.Encoding]::UTF8; [Console]::OutputEncoding=[Text.Encoding]::UTF8; "
            + "$s=[Console]::In.ReadToEnd(); try { Invoke-Expression $s } catch { Write-Output ('MYTEAM-ERROR ' + $_.Exception.Message); exit 1 }"
        let encoded = Data(bootstrap.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }).base64EncodedString()
        return "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + encoded
    }

    /// Reads the result of a pairing script run over SSH.
    public static func installed(_ output: String) -> Result<Void, ClientError> {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains("MYTEAM-PAIRED") { return .success(()) }
        if let error = lines.last(where: { $0.hasPrefix("MYTEAM-ERROR ") }) {
            return .failure(ClientError(String(error.dropFirst(13))))
        }
        return .failure(ClientError("自动配对没有完成。请确认对方账户可以写入自己的 ~/.ssh，或改用「请对方运行命令」。"))
    }

    public static func command(for os: DesktopOS, key: Key, vncPort: Int) -> String {
        os == .windows ? windows(key, vncPort: vncPort) : unix(key, vncPort: vncPort, mac: os == .mac)
    }

    /// The gate never evaluates client text. Only fixed words select an action.
    static let unixGate = #"""
    #!/bin/sh
    # Myteam pairing gate. Runs fixed operations only; the client command is never evaluated.
    d="$HOME/.local/share/myteam-desktop"
    id="$1"
    case "$id" in ""|*[!0-9a-f]*) exit 1 ;; esac
    if test -L "$d/paired-$id" || ! test -f "$d/paired-$id"; then echo MYTEAM-REVOKED; exit 1; fi
    os=$(uname -s)
    case "${SSH_ORIGINAL_COMMAND:-}" in
    "uname -s") echo "$os" ;;
    myteam-unpair)
      rm -f "$d/paired-$id"
      k="$HOME/.ssh/authorized_keys"
      if test -f "$k" && ! test -L "$k"; then
        grep -v "Myteam-Link-$id" "$k" > "$k.myteam-unpair"
        cat "$k.myteam-unpair" > "$k"
        rm -f "$k.myteam-unpair"
      fi
      echo MYTEAM-UNPAIRED ;;
    myteam-thumb)
      if test "$os" = Darwin; then
        t=$(mktemp -d) || exit 1
        if /usr/sbin/screencapture -x -t jpg "$t/s.jpg" 2>/dev/null && test -s "$t/s.jpg" &&
           /usr/bin/sips -Z 480 -s formatOptions 55 "$t/s.jpg" --out "$t/t.jpg" >/dev/null 2>&1; then
          echo MYTEAM-THUMB
          /usr/bin/base64 < "$t/t.jpg"
        else
          echo MYTEAM-NOSCREEN
        fi
        rm -rf "$t"
      elif test -f "$d/host.py" && ! test -L "$d/host.py"; then
        exec /usr/bin/python3 -I "$d/host.py" --paired "$id"
      else
        echo MYTEAM-NOCOMPONENT
      fi ;;
    myteam-check\ *)
      if test "$os" = Linux && test -f "$d/host.py" && ! test -L "$d/host.py"; then
        exec /usr/bin/python3 -I "$d/host.py" --paired "$id"
      fi
      echo MYTEAM-RESTRICTED ;;
    *)
      if test "$os" = Linux && test -f "$d/host.py" && ! test -L "$d/host.py"; then
        exec /usr/bin/python3 -I "$d/host.py" --paired "$id"
      fi
      exit 1 ;;
    esac
    """#

    static func unix(_ key: Key, vncPort: Int, mac: Bool) -> String {
        let entry = #"restrict,port-forwarding,permitopen="127.0.0.1:\#(vncPort)",command="/bin/sh .local/share/myteam-desktop/link.sh \#(key.id)" ssh-ed25519 \#(key.blob) Myteam-Link-\#(key.id)"#
        let hint = mac
            ? """
              echo "下一步：系统设置 → 通用 → 共享，打开「远程登录」。查看桌面还需打开「屏幕共享」。"
              echo "缩略图需要在 隐私与安全性 → 屏幕录制 中允许 sshd-keygen-wrapper。"
              """
            : #"echo "下一步：确认 SSH 服务已开启（例如 sudo systemctl enable --now ssh）。""#
        return """
        sh <<'MYTEAM'
        set -eu
        umask 077
        d="$HOME/.local/share/myteam-desktop"
        mkdir -p "$d" "$HOME/.ssh"
        test ! -L "$d/link.sh" && test ! -L "$HOME/.ssh/authorized_keys"
        cat > "$d/link.sh" <<'LINK'
        \(unixGate)
        LINK
        chmod 700 "$d/link.sh"
        rm -f "$d/paired-\(key.id)"
        : > "$d/paired-\(key.id)"
        k="$HOME/.ssh/authorized_keys"
        touch "$k"
        chmod 600 "$k"
        grep -Fq '\(key.blob)' "$k" || printf '\\n%s\\n' '\(entry)' >> "$k"
        f=/etc/ssh/ssh_host_ed25519_key.pub
        test -r "$f" || f=/etc/ssh_host_ed25519_key.pub
        c=$(ssh-keygen -lf "$f" -E sha256 | awk '{print $2}' | cut -c8-19 | tr 'a-z' 'A-Z')
        echo
        echo "已允许 Myteam 配对。请把配对码告诉对方：$(echo "$c" | cut -c1-4)-$(echo "$c" | cut -c5-8)-$(echo "$c" | cut -c9-12)"
        \(hint)
        echo MYTEAM-PAIRED
        MYTEAM
        """
    }

    static let windowsGate = #"""
    param([string]$Id)
    # Myteam pairing gate. Runs fixed operations only; the client command is never evaluated.
    $ErrorActionPreference = 'Stop'
    $d = Split-Path -Parent $MyInvocation.MyCommand.Path
    $grant = Join-Path $d "paired-$Id"
    if ($Id -notmatch '^[0-9a-f]{64}$' -or -not (Test-Path -LiteralPath $grant -PathType Leaf)) { 'MYTEAM-REVOKED'; exit 1 }
    $c = "$env:SSH_ORIGINAL_COMMAND"
    if ($c -eq 'uname -s' -or $c.StartsWith('powershell.exe -NoLogo')) {
      $gpu = Get-Process -Name MyteamVideoHost -ErrorAction SilentlyContinue | Where-Object { Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 5901 -State Listen -OwningProcess $_.Id -ErrorAction SilentlyContinue }
      if ($gpu) { 'Myteam-Windows-GPU' } else { 'Myteam-Windows' }
    } elseif ($c -eq 'myteam-thumb') {
      $f = Join-Path $d 'thumb.jpg'
      $before = if (Test-Path $f) { (Get-Item $f).LastWriteTimeUtc } else { [datetime]::MinValue }
      Start-ScheduledTask -TaskName 'Myteam Thumbnail'
      $until = (Get-Date).AddSeconds(5)
      while ((Get-Date) -lt $until -and -not ((Test-Path $f) -and (Get-Item $f).LastWriteTimeUtc -gt $before)) { Start-Sleep -Milliseconds 150 }
      if ((Test-Path $f) -and (Get-Item $f).LastWriteTimeUtc -gt $before) {
        'MYTEAM-THUMB'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($f))
      } else { 'MYTEAM-NOSCREEN' }
    } elseif ($c -eq 'myteam-unpair') {
      Remove-Item -Force -LiteralPath $grant
      $k = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
      if (Test-Path $k) { Set-Content -Encoding ASCII $k (Get-Content $k | Where-Object { $_ -notmatch "Myteam-Link-$Id" }) }
      'MYTEAM-UNPAIRED'
    } else { exit 1 }
    """#

    static let windowsCapture = #"""
    # Runs in the signed-in user's desktop session through the Myteam Thumbnail task.
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type -Name Dpi -Namespace Myteam -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
    [void][Myteam.Dpi]::SetProcessDPIAware()
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $full = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($full)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $full.Size)
    $w = 480; $h = [int]($b.Height * $w / $b.Width)
    $small = New-Object System.Drawing.Bitmap $full, $w, $h
    $jpeg = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
    $q = New-Object System.Drawing.Imaging.EncoderParameters 1
    $q.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), 55L
    $tmp = Join-Path $PSScriptRoot 'thumb.tmp'
    $small.Save($tmp, $jpeg, $q)
    $g.Dispose(); $full.Dispose(); $small.Dispose()
    Move-Item -Force $tmp (Join-Path $PSScriptRoot 'thumb.jpg')
    """#

    static func windows(_ key: Key, vncPort: Int) -> String {
        #"""
        & {
        $ErrorActionPreference = 'Stop'
        if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) { throw '没有找到 OpenSSH 服务器。请在 设置 → 系统 → 可选功能 中添加「OpenSSH 服务器」，启动 sshd 服务后重新粘贴。' }
        $hostKey = Join-Path $env:ProgramData 'ssh\ssh_host_ed25519_key.pub'
        if (-not (Test-Path $hostKey)) { throw 'sshd 尚未生成主机密钥。请先启动 sshd 服务（Start-Service sshd）后重新粘贴。' }
        $me = [Security.Principal.WindowsIdentity]::GetCurrent()
        $admin = $me.Groups | Where-Object { $_.Value -eq 'S-1-5-32-544' }
        if ($admin -and -not ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw '这个账户属于管理员组。请右键 PowerShell 选「以管理员身份运行」，再粘贴一次。' }
        $d = Join-Path $env:LOCALAPPDATA 'Myteam'
        New-Item -ItemType Directory -Force $d | Out-Null
        Set-Content -Encoding UTF8 (Join-Path $d 'link.ps1') @'
        \#(windowsGate)
        '@
        Set-Content -Encoding UTF8 (Join-Path $d 'thumb.ps1') @'
        \#(windowsCapture)
        '@
        Set-Content -Encoding ASCII (Join-Path $d 'thumb.vbs') ('CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""' + (Join-Path $d 'thumb.ps1') + '""", 0, False')
        $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument ('//B //Nologo "' + (Join-Path $d 'thumb.vbs') + '"')
        $principal = New-ScheduledTaskPrincipal -UserId $me.Name -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Seconds 30)
        Register-ScheduledTask -Force -TaskName 'Myteam Thumbnail' -Action $action -Principal $principal -Settings $settings | Out-Null
        New-Item -ItemType File -Force (Join-Path $d 'paired-\#(key.id)') | Out-Null
        if ($admin) { $k = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys' }
        else { $k = Join-Path $env:USERPROFILE '.ssh\authorized_keys'; New-Item -ItemType Directory -Force (Split-Path $k) | Out-Null }
        $line = 'restrict,port-forwarding,permitopen="127.0.0.1:\#(vncPort)",permitopen="127.0.0.1:5901",command="powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"' + (Join-Path $d 'link.ps1') + '\" \#(key.id)" ssh-ed25519 \#(key.blob) Myteam-Link-\#(key.id)'
        if (-not (Test-Path $k) -or -not (Select-String -Quiet -SimpleMatch '\#(key.blob)' $k)) { Add-Content -Encoding ASCII $k $line }
        if ($admin) { icacls $k /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null }
        $blob = (Get-Content $hostKey).Split(' ')[1]
        $c = [Convert]::ToBase64String([Security.Cryptography.SHA256]::Create().ComputeHash([Convert]::FromBase64String($blob))).Substring(0, 12).ToUpper()
        Write-Host ''
        Write-Host ('已允许 Myteam 配对。请把配对码告诉对方：' + $c.Substring(0, 4) + '-' + $c.Substring(4, 4) + '-' + $c.Substring(8, 4))
        Write-Output 'MYTEAM-PAIRED'
        }
        """#
    }
}
