import 'dart:io' show File, Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/ios_system_bridge.dart';
import '../../core/rust_bridge.dart';
import '../../core/webrtc_client.dart';
import '../../src/bridge/generated/api.dart'
    show DeviceDto, HealthReportDto, TelemetryDto;
import '../../theme/brutal_tokens.dart';
import '../../theme/brutal_widgets.dart';
import '../settings/settings_screen.dart';
import '../stage/stage_screen.dart';
import 'qr_scanner_screen.dart';

/// Layar 1 — Radar & Host Discovery (docs/DESIGN.md).
///
/// Supports 1-step QR scan (auto-pair + instant mirror), mDNS LAN auto-radar
/// with 6-digit PIN modal, and manual IP fallback.
class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({
    super.key,
    required this.health,
    this.loopback,
    this.protocolOk,
    this.autoDiscover = true,
  });

  final HealthReportDto health;
  /// Injectable in widget tests so no native library is required.
  final TelemetryDto? loopback;
  final bool? protocolOk;
  final bool autoDiscover;

  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> {
  List<DeviceDto> _devices = const [];
  final Map<String, String> _pairedTokens = <String, String>{};
  String _savedPassword = '';
  bool _discovering = false;
  bool _pairing = false;
  String? _bannerError;

  @override
  void initState() {
    super.initState();
    _loadSavedPassword();
    if (widget.autoDiscover) {
      _discover();
    }
  }

  Future<void> _loadSavedPassword() async {
    try {
      final dir = await IosSystemBridge.getSupportDirectory();
      final file = File('${dir.path}/ar_saved_password.txt');
      if (await file.exists()) {
        final raw = (await file.readAsString()).trim();
        if (raw.length >= 4 && mounted) {
          setState(() => _savedPassword = raw);
        }
      }
    } catch (_) {}
  }

  Future<void> _persistSavedPassword(String secret) async {
    final trimmed = secret.trim();
    _savedPassword = trimmed;
    try {
      final dir = await IosSystemBridge.getSupportDirectory();
      final file = File('${dir.path}/ar_saved_password.txt');
      if (trimmed.isEmpty) {
        if (await file.exists()) await file.delete();
      } else {
        await file.writeAsString(trimmed);
      }
    } catch (_) {}
  }

  Future<void> _discover() async {
    if (_discovering) return;
    setState(() {
      _discovering = true;
      _bannerError = null;
    });
    try {
      // On iOS, native Bonjour (NetServiceBrowser via mDNSResponder) works
      // without Apple's restricted raw multicast entitlement. On other OSes,
      // Rust `mdns-sd` handles LAN discovery.
      final iosDevices = await IosSystemBridge.discoverBonjourHosts(timeoutMs: 2500);
      final devices = iosDevices ?? await RustBridge.discoverHosts(timeoutMs: 2500);
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _discovering = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _discovering = false;
        _bannerError = 'mDNS scan error: $error';
      });
    }
  }

  String get _clientPubkey => switch (Platform.operatingSystem) {
        'ios' => 'ios-ar-client',
        'android' => 'android-ar-client',
        'linux' => 'linux-ar-client',
        'windows' => 'windows-ar-client',
        'macos' => 'macos-ar-client',
        _ => 'ar-client',
      };

  bool get _supportsCameraQr =>
      Platform.isIOS || Platform.isAndroid || Platform.isMacOS;

  /// 1-step QR flow: Scan QR -> POST /pair/qr (using QR secret token) -> open Live Stage.
  Future<void> _scanAndConnect() async {
    if (!_supportsCameraQr) {
      _openManualModal();
      return;
    }
    final uri = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => const QrScannerScreen()),
    );
    if (uri == null || !mounted) return;

    setState(() {
      _pairing = true;
      _bannerError = null;
    });
    try {
      final qr = RustBridge.decodePairingUri(uri);
      final result = await RustBridge.pairWithQr(
        uri: uri,
        pubkey: _clientPubkey,
      );
      if (!mounted) return;
      final token = result.sessionToken;
      if (!result.accepted || token == null || token.isEmpty) {
        setState(() {
          _pairing = false;
          _bannerError = 'Pairing ditolak oleh host.';
        });
        return;
      }
      setState(() {
        _pairing = false;
        _pairedTokens['${qr.ips.first}:${qr.port}'] = token;
      });
      _openStage(
        hostName: qr.hostId,
        hostIp: qr.ips.first,
        hostIps: qr.ips,
        hostPort: qr.port,
        sessionToken: token,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pairing = false;
        _bannerError = 'QR Pair gagal: $error\nPastikan iPhone & laptop di Wi-Fi yang sama dan QR belum expired.';
      });
    }
  }

  void _openPinModal({
    required String hostName,
    required String ip,
    required int port,
  }) {
    final pinController = TextEditingController(text: _savedPassword);
    var submitted = false;
    var obscureSecret = _savedPassword.isNotEmpty;
    var rememberPassword = true;

    Future<void> submitSecret(BuildContext sheetCtx) async {
      if (submitted) return;
      final secret = pinController.text.trim();
      if (secret.length < 4) return;
      submitted = true;
      Navigator.pop(sheetCtx);
      if (rememberPassword) {
        await _persistSavedPassword(secret);
      }
      await _pairWithPinAndOpen(
        hostName: hostName,
        ip: ip,
        port: port,
        pin: secret,
      );
    }

    showBrutalSheet<void>(
      context: context,
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final secretLen = pinController.text.trim().length;
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'CONNECT $hostName',
                        style: Theme.of(context).textTheme.titleLarge,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    BrutalButton(
                      label: '✕',
                      small: true,
                      variant: BrutalVariant.ghost,
                      onPressed: () => Navigator.pop(sheetCtx),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    BrutalBadge(
                        label: '$ip:$port', color: BrutalColors.blue, small: true),
                    BrutalBadge(
                      label: secretLen >= 4 ? 'SIAP CONNECT' : 'MIN 4 KARAKTER',
                      color: secretLen >= 4
                          ? BrutalColors.mint
                          : BrutalColors.yellow,
                      small: true,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: pinController,
                  obscureText: obscureSecret,
                  keyboardType: TextInputType.visiblePassword,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(64),
                  ],
                  autofocus: _savedPassword.isEmpty,
                  textAlign: TextAlign.center,
                  style: BrutalTokens.mono.copyWith(
                    fontSize: 22,
                    letterSpacing: 4,
                  ),
                  onChanged: (_) => setSheetState(() {}),
                  onSubmitted: (_) => submitSecret(sheetCtx),
                  decoration: InputDecoration(
                    labelText: 'PASSWORD TETAP / PIN 6-DIGIT',
                    hintText: 'Contoh: 2743426 atau PIN 6 digit',
                    filled: true,
                    fillColor: BrutalColors.white,
                    suffixIcon: IconButton(
                      icon: Icon(
                        obscureSecret ? Icons.visibility : Icons.visibility_off,
                        color: BrutalColors.ink,
                      ),
                      onPressed: () =>
                          setSheetState(() => obscureSecret = !obscureSecret),
                    ),
                    border: const OutlineInputBorder(
                      borderSide: BorderSide(
                          color: BrutalColors.ink, width: BrutalTokens.stroke),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    BrutalButton(
                      label: rememberPassword
                          ? '✓ INGAT PASSWORD'
                          : 'INGAT PASSWORD',
                      small: true,
                      variant: rememberPassword
                          ? BrutalVariant.primary
                          : BrutalVariant.ghost,
                      onPressed: () => setSheetState(
                          () => rememberPassword = !rememberPassword),
                    ),
                    const Spacer(),
                    if (pinController.text.isNotEmpty)
                      BrutalButton(
                        label: 'HAPUS',
                        small: true,
                        variant: BrutalVariant.ghost,
                        onPressed: () {
                          pinController.clear();
                          _persistSavedPassword('');
                          setSheetState(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                BrutalButton(
                  label: 'CONNECT & MIRROR →',
                  variant: BrutalVariant.mint,
                  expanded: true,
                  onPressed: () => submitSecret(sheetCtx),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openManualModal() {
    final ipController = TextEditingController();
    final portController = TextEditingController(text: '7878');
    final pinController = TextEditingController(text: _savedPassword);

    showBrutalSheet<void>(
      context: context,
      child: Builder(
        builder: (sheetCtx) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('MANUAL IP CONNECT',
                      style: Theme.of(context).textTheme.titleLarge),
                  BrutalButton(
                    label: '✕',
                    small: true,
                    variant: BrutalVariant.ghost,
                    onPressed: () => Navigator.pop(sheetCtx),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: ipController,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'LAPTOP IP (atau paste PAIR URI)',
                  hintText: '192.168.0.101',
                  filled: true,
                  fillColor: BrutalColors.white,
                  border: OutlineInputBorder(
                    borderSide: BorderSide(
                        color: BrutalColors.ink, width: BrutalTokens.stroke),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: portController,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'PORT',
                        filled: true,
                        fillColor: BrutalColors.white,
                        border: OutlineInputBorder(
                          borderSide: BorderSide(
                              color: BrutalColors.ink,
                              width: BrutalTokens.stroke),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: pinController,
                      keyboardType: TextInputType.visiblePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.done,
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(64),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'PASSWORD / PIN',
                        hintText: '2743426 atau PIN',
                        filled: true,
                        fillColor: BrutalColors.white,
                        border: OutlineInputBorder(
                          borderSide: BorderSide(
                              color: BrutalColors.ink,
                              width: BrutalTokens.stroke),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              BrutalButton(
                label: 'CONNECT & MIRROR →',
                variant: BrutalVariant.primary,
                expanded: true,
                onPressed: () async {
                  final rawInput = ipController.text.trim();
                  final pin = pinController.text.trim();
                  final port = int.tryParse(portController.text.trim()) ?? 7878;
                  Navigator.pop(sheetCtx);

                  if (rawInput.startsWith('arremote://pair')) {
                    try {
                      final qr = RustBridge.decodePairingUri(rawInput);
                      if (pin.isEmpty) {
                        setState(() => _pairing = true);
                        final res = await RustBridge.pairWithQr(
                          uri: rawInput,
                          pubkey: _clientPubkey,
                        );
                        if (!mounted) return;
                        setState(() => _pairing = false);
                        if (res.accepted && res.sessionToken != null) {
                          _openStage(
                            hostName: qr.hostId,
                            hostIp: qr.ips.first,
                            hostPort: qr.port,
                            sessionToken: res.sessionToken!,
                          );
                        }
                      } else {
                        await _pairWithPinAndOpen(
                          hostName: qr.hostId,
                          ip: qr.ips.first,
                          port: qr.port,
                          pin: pin,
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        setState(() => _bannerError = 'URI tidak valid: $e');
                      }
                    }
                  } else if (rawInput.isNotEmpty) {
                    await _pairWithPinAndOpen(
                      hostName: rawInput,
                      ip: rawInput,
                      port: port,
                      pin: pin,
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pairWithPinAndOpen({
    required String hostName,
    required String ip,
    required int port,
    required String pin,
  }) async {
    setState(() {
      _pairing = true;
      _bannerError = null;
    });
    try {
      final res = await RustBridge.pairWithPin(
        ip: ip,
        port: port,
        pin: pin,
        pubkey: _clientPubkey,
      );
      if (!mounted) return;
      setState(() => _pairing = false);
      final token = res.sessionToken;
      if (res.accepted && token != null && token.isNotEmpty) {
        _pairedTokens['$ip:$port'] = token;
        _openStage(
          hostName: hostName,
          hostIp: ip,
          hostPort: port,
          sessionToken: token,
        );
      } else {
        setState(() => _bannerError = 'Password / PIN ditolak oleh host.');
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pairing = false;
        _bannerError = 'Pair gagal ($ip:$port): $error';
      });
    }
  }

  void _openStage({
    required String hostName,
    required String hostIp,
    List<String> hostIps = const <String>[],
    required int hostPort,
    required String sessionToken,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StageScreen(
          telemetry: widget.loopback ?? RustBridge.loopbackSelfTest(),
          hostName: hostName,
          hostIp: hostIp,
          hostIps: hostIps.isEmpty ? <String>[hostIp] : hostIps,
          hostPort: hostPort,
          sessionToken: sessionToken,
        ),
      ),
    );
  }

  Color _osColor(String badge) => switch (badge) {
        'MACOS' => BrutalColors.blue,
        'LINUX' || 'CACHYOS' => BrutalColors.mint,
        'WIN' => BrutalColors.yellow,
        _ => BrutalColors.paperAlt,
      };

  @override
  Widget build(BuildContext context) {
    final fallbackTelemetry = widget.loopback ?? RustBridge.loopbackSelfTest();

    return Scaffold(
      appBar: AppBar(
        title: Text('AR // REMOTE', style: Theme.of(context).textTheme.titleLarge),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: BrutalBadge(
              label: 'v${widget.health.version}',
              color: BrutalColors.paperAlt,
              small: true,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: BrutalBadge(
              label: widget.health.ok ? 'USB / LAN' : 'CORE ERR',
              color: widget.health.ok ? BrutalColors.mint : BrutalColors.danger,
              small: true,
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Hero CTA per docs/DESIGN.md
            BrutalButton(
              label: _pairing
                  ? 'PAIRING TO LAPTOP...'
                  : (_supportsCameraQr ? '⊞ SCAN QR CODE' : '⊞ PASTE PAIR URI / IP'),
              icon: _supportsCameraQr ? Icons.qr_code_scanner : Icons.lan,
              expanded: true,
              onPressed: () {
                if (!_pairing) _scanAndConnect();
              },
            ),
            const SizedBox(height: 10),
            Text(
              'Buka AR Remote Desktop Host di laptop, tekan START, lalu scan QR untuk langsung mirror + facecam.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),

            if (_bannerError != null) ...[
              const SizedBox(height: 16),
              BrutalCard(
                color: BrutalColors.orange,
                child: Text(
                  _bannerError!,
                  style: BrutalTokens.mono.copyWith(fontSize: 12),
                ),
              ),
            ],

            const SizedBox(height: 12),
            BrutalCard(
              color: BrutalColors.paperAlt,
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BrutalBadge(
                    label: '⚡ USB',
                    color: BrutalColors.yellow,
                    small: true,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Mode Kabel USB (<10ms & 12–20 Mbps): colok kabel ke laptop lalu aktifkan Personal Hotspot (iPhone: USB Only) atau USB Tethering (Android). Host otomatis memprioritaskan rute kabel USB!',
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('LAPTOP DI WI-FI LOKAL', style: Theme.of(context).textTheme.titleLarge),
                BrutalButton(
                  label: _discovering ? 'SCAN...' : 'REFRESH',
                  icon: Icons.radar,
                  small: true,
                  variant: BrutalVariant.blue,
                  onPressed: () {
                    if (!_discovering) _discover();
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),

            if (_devices.isEmpty)
              BrutalCard(
                color: BrutalColors.paperAlt,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _discovering
                          ? 'Mencari laptop di jaringan lokal (mDNS)...'
                          : 'Belum ada laptop terdeteksi otomatis.',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Pastikan AR Remote Desktop Host sedang berjalan di Wi-Fi yang sama, atau gunakan tombol SCAN QR CODE di atas.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              )
            else
              Column(
                children: [
                  for (final device in _devices)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: BrutalCard(
                        color: BrutalColors.white,
                        onTap: () {
                          if (device.addresses.isEmpty) return;
                          final ip = device.addresses.first;
                          final cachedToken = _pairedTokens['$ip:${device.port}'];
                          if (cachedToken != null) {
                            _openStage(
                              hostName: device.name,
                              hostIp: ip,
                              hostIps: device.addresses,
                              hostPort: device.port,
                              sessionToken: cachedToken,
                            );
                          } else {
                            _openPinModal(
                              hostName: device.name,
                              ip: ip,
                              port: device.port,
                            );
                          }
                        },
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      BrutalBadge(
                                        label: device.osBadge,
                                        color: _osColor(device.osBadge),
                                        small: true,
                                      ),
                                      if (device.addresses.any(WebrtcClient.isUsbHostIp)) ...[
                                        const SizedBox(width: 6),
                                        const BrutalBadge(
                                          label: '⚡ USB',
                                          color: BrutalColors.yellow,
                                          small: true,
                                        ),
                                      ],
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          device.name,
                                          style: Theme.of(context).textTheme.titleMedium,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '${device.addresses.isEmpty ? "-" : device.addresses.first}:${device.port}',
                                    style: BrutalTokens.mono.copyWith(fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            BrutalBadge(
                              label: _pairedTokens.containsKey(
                                      '${device.addresses.isEmpty ? "" : device.addresses.first}:${device.port}')
                                  ? 'PAIRED ✓'
                                  : 'CONNECT →',
                              color: _pairedTokens.containsKey(
                                      '${device.addresses.isEmpty ? "" : device.addresses.first}:${device.port}')
                                  ? BrutalColors.mint
                                  : BrutalColors.yellow,
                              small: true,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),

            const SizedBox(height: 12),
            BrutalCard(
              color: BrutalColors.paperAlt,
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const BrutalBadge(
                    label: '⚡ USB',
                    color: BrutalColors.yellow,
                    small: true,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Mode Kabel USB (<10ms & 12–20 Mbps): colok kabel ke laptop lalu aktifkan Personal Hotspot (iPhone: USB Only) atau USB Tethering (Android). Host otomatis memprioritaskan rute kabel USB!',
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: BrutalButton(
                    label: '+ MANUAL IP',
                    icon: Icons.lan,
                    small: true,
                    expanded: true,
                    variant: BrutalVariant.ghost,
                    onPressed: _openManualModal,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: BrutalButton(
                    label: 'SETTINGS',
                    icon: Icons.settings,
                    small: true,
                    expanded: true,
                    variant: BrutalVariant.ghost,
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SettingsScreen(health: widget.health),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            BrutalButton(
              label: 'TEST FACECAM STUDIO (OFFLINE)',
              icon: Icons.face_retouching_natural,
              small: true,
              expanded: true,
              variant: BrutalVariant.mint,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => StageScreen(telemetry: fallbackTelemetry),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
