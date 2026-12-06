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

/// Layar 1 — Local Host Discovery & Connection.
///
/// Clean, flat, zero-emoji utility screen designed for compact phones:
/// 1-step QR scan, mDNS/Bonjour local device list with permanent password or
/// 6-digit PIN login (with remember-password support), and Manual IP connect.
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
      final iosDevices =
          await IosSystemBridge.discoverBonjourHosts(timeoutMs: 2200);
      final devices =
          iosDevices ?? await RustBridge.discoverHosts(timeoutMs: 2200);
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _discovering = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _discovering = false;
        _bannerError = 'Scan mDNS gagal: $error';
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

  /// 1-step QR flow: Scan QR -> POST /pair/qr -> open Live Stage.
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
        _bannerError =
            'QR Pair gagal: $error. Pastikan HP dan laptop di jaringan yang sama.';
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
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            hostName,
                            style: Theme.of(context).textTheme.titleLarge,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$ip:$port',
                            style: BrutalTokens.mono.copyWith(
                              fontSize: 12,
                              color: BrutalColors.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(sheetCtx),
                      icon: const Icon(Icons.close, size: 20),
                      color: BrutalColors.inkMuted,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Password tetap atau PIN 6-digit',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontSize: 13,
                      ),
                ),
                const SizedBox(height: 6),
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
                  style: BrutalTokens.mono.copyWith(
                    fontSize: 18,
                    letterSpacing: 2,
                    color: BrutalColors.ink,
                  ),
                  onChanged: (_) => setSheetState(() {}),
                  onSubmitted: (_) => submitSecret(sheetCtx),
                  decoration: InputDecoration(
                    hintText: 'Masukkan password (mis. 2743426) atau PIN',
                    hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontSize: 13,
                        ),
                    filled: true,
                    fillColor: BrutalColors.white,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                    suffixIcon: IconButton(
                      icon: Icon(
                        obscureSecret
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                        color: BrutalColors.inkMuted,
                      ),
                      onPressed: () =>
                          setSheetState(() => obscureSecret = !obscureSecret),
                    ),
                    enabledBorder: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(BrutalTokens.radiusCard),
                      borderSide:
                          BorderSide(color: BrutalColors.borderStrong, width: 1),
                    ),
                    focusedBorder: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(BrutalTokens.radiusCard),
                      borderSide: BorderSide(color: BrutalColors.ink, width: 1.5),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      height: 28,
                      width: 28,
                      child: Checkbox(
                        value: rememberPassword,
                        activeColor: BrutalColors.ink,
                        onChanged: (v) => setSheetState(
                            () => rememberPassword = v ?? true),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () => setSheetState(
                          () => rememberPassword = !rememberPassword),
                      child: Text(
                        'Ingat password di HP ini',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: BrutalColors.ink,
                            ),
                      ),
                    ),
                    const Spacer(),
                    if (pinController.text.isNotEmpty)
                      TextButton(
                        onPressed: () {
                          pinController.clear();
                          _persistSavedPassword('');
                          setSheetState(() {});
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: BrutalColors.inkMuted,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Hapus'),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                BrutalButton(
                  label: secretLen >= 4 ? 'Connect' : 'Min 4 Karakter',
                  variant: secretLen >= 4
                      ? BrutalVariant.primary
                      : BrutalVariant.ghost,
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
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Manual IP Connect',
                      style: Theme.of(context).textTheme.titleLarge),
                  IconButton(
                    onPressed: () => Navigator.pop(sheetCtx),
                    icon: const Icon(Icons.close, size: 20),
                    color: BrutalColors.inkMuted,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'Alamat IP atau Pair URI',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontSize: 13),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: ipController,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autofocus: true,
                style: BrutalTokens.mono.copyWith(fontSize: 14),
                decoration: const InputDecoration(
                  hintText: '192.168.0.101 atau arremote://pair?...',
                  filled: true,
                  fillColor: BrutalColors.white,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.all(BrutalTokens.radiusCard),
                    borderSide:
                        BorderSide(color: BrutalColors.borderStrong, width: 1),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.all(BrutalTokens.radiusCard),
                    borderSide: BorderSide(color: BrutalColors.ink, width: 1.5),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Port',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontSize: 13),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: portController,
                          keyboardType: TextInputType.number,
                          textInputAction: TextInputAction.next,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          style: BrutalTokens.mono.copyWith(fontSize: 14),
                          decoration: const InputDecoration(
                            filled: true,
                            fillColor: BrutalColors.white,
                            contentPadding: EdgeInsets.symmetric(
                                horizontal: 12, vertical: 11),
                            enabledBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(BrutalTokens.radiusCard),
                              borderSide: BorderSide(
                                  color: BrutalColors.borderStrong, width: 1),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(BrutalTokens.radiusCard),
                              borderSide:
                                  BorderSide(color: BrutalColors.ink, width: 1.5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Password / PIN',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontSize: 13),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: pinController,
                          keyboardType: TextInputType.visiblePassword,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(64),
                          ],
                          style: BrutalTokens.mono.copyWith(fontSize: 14),
                          decoration: const InputDecoration(
                            hintText: '2743426 atau PIN',
                            filled: true,
                            fillColor: BrutalColors.white,
                            contentPadding: EdgeInsets.symmetric(
                                horizontal: 12, vertical: 11),
                            enabledBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(BrutalTokens.radiusCard),
                              borderSide: BorderSide(
                                  color: BrutalColors.borderStrong, width: 1),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(BrutalTokens.radiusCard),
                              borderSide:
                                  BorderSide(color: BrutalColors.ink, width: 1.5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              BrutalButton(
                label: 'Connect',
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
                    if (pin.length >= 4) {
                      await _persistSavedPassword(pin);
                    }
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
        _bannerError = 'Gagal terhubung ke $ip:$port ($error)';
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

  Widget _buildDeviceRow(DeviceDto device) {
    final ip = device.addresses.isEmpty ? '-' : device.addresses.first;
    final key = '$ip:${device.port}';
    final isPaired = _pairedTokens.containsKey(key);
    final hasUsb = device.addresses.any(WebrtcClient.isUsbHostIp);

    return InkWell(
      onTap: () {
        if (device.addresses.isEmpty) return;
        final cachedToken = _pairedTokens[key];
        if (cachedToken != null) {
          _openStage(
            hostName: device.name,
            hostIp: ip,
            hostIps: device.addresses,
            hostPort: device.port,
            sessionToken: cachedToken,
          );
        } else {
          _openPinModal(hostName: device.name, ip: ip, port: device.port);
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Icon(
              hasUsb ? Icons.usb : Icons.laptop_mac_outlined,
              size: 20,
              color: hasUsb ? BrutalColors.blue : BrutalColors.inkMuted,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          device.name,
                          style: Theme.of(context).textTheme.titleMedium,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      BrutalBadge(
                        label: device.osBadge,
                        color: BrutalColors.paperAlt,
                        textColor: BrutalColors.inkMuted,
                        small: true,
                      ),
                      if (hasUsb) ...[
                        const SizedBox(width: 4),
                        const BrutalBadge(
                          label: 'USB',
                          icon: Icons.usb,
                          color: BrutalColors.blueSoft,
                          textColor: BrutalColors.blueInk,
                          small: true,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$ip:${device.port}',
                    style: BrutalTokens.mono.copyWith(
                      fontSize: 12,
                      color: BrutalColors.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            BrutalBadge(
              label: isPaired ? 'Paired' : 'Connect',
              icon: isPaired ? Icons.check : Icons.chevron_right,
              color: isPaired ? BrutalColors.mintSoft : BrutalColors.ink,
              textColor: isPaired ? BrutalColors.mintInk : BrutalColors.white,
              small: true,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            Text('AR Remote', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(width: 8),
            Text(
              'v${widget.health.version}',
              style: BrutalTokens.mono.copyWith(
                fontSize: 11.5,
                color: BrutalColors.inkMuted,
              ),
            ),
          ],
        ),
        actions: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color:
                      widget.health.ok ? BrutalColors.mint : BrutalColors.danger,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                widget.health.ok ? 'LAN' : 'ERR',
                style: BrutalTokens.mono.copyWith(
                  fontSize: 11,
                  color: BrutalColors.inkMuted,
                ),
              ),
            ],
          ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined, size: 21),
            color: BrutalColors.ink,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SettingsScreen(health: widget.health),
              ),
            ),
          ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
      ),
      body: RepaintBoundary(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Primary & secondary connection actions on one clean row
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: BrutalButton(
                    label: _pairing
                        ? 'Pairing...'
                        : (_supportsCameraQr ? 'Scan QR' : 'Pair URI'),
                    icon: _supportsCameraQr
                        ? Icons.qr_code_scanner
                        : Icons.link_outlined,
                    expanded: true,
                    onPressed: () {
                      if (!_pairing) _scanAndConnect();
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: BrutalButton(
                    label: 'Manual IP',
                    icon: Icons.lan_outlined,
                    variant: BrutalVariant.ghost,
                    expanded: true,
                    onPressed: _openManualModal,
                  ),
                ),
              ],
            ),

            if (_bannerError != null) ...[
              const SizedBox(height: 12),
              BrutalCard(
                color: BrutalColors.dangerSoft,
                borderColor: BrutalColors.danger.withValues(alpha: 0.3),
                padding: const EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 17, color: BrutalColors.dangerInk),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _bannerError!,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: BrutalColors.dangerInk,
                              fontSize: 12.5,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Perangkat Lokal',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                GestureDetector(
                  onTap: _discovering ? null : _discover,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.refresh,
                          size: 15,
                          color: _discovering
                              ? BrutalColors.inkMuted
                              : BrutalColors.ink,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _discovering ? 'Memindai...' : 'Refresh',
                          style:
                              Theme.of(context).textTheme.labelLarge?.copyWith(
                                    fontSize: 12.5,
                                    color: _discovering
                                        ? BrutalColors.inkMuted
                                        : BrutalColors.ink,
                                  ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            if (_devices.isEmpty)
              BrutalCard(
                color: BrutalColors.white,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _discovering
                          ? 'Mencari laptop di jaringan lokal...'
                          : 'Belum ada laptop terdeteksi',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Jalankan AR Remote Desktop Host di laptop lalu tekan START. Hubungkan lewat daftar ini (pakai password tetap), Scan QR, atau Manual IP.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              )
            else
              BrutalCard(
                color: BrutalColors.white,
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (var i = 0; i < _devices.length; i++) ...[
                      _buildDeviceRow(_devices[i]),
                      if (i < _devices.length - 1) const Divider(height: 1),
                    ],
                  ],
                ),
              ),

            const SizedBox(height: 16),
            // Single quiet USB wired connection tip (no duplicate loud boxes)
            BrutalCard(
              color: BrutalColors.paperAlt,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(Icons.usb, size: 16, color: BrutalColors.inkMuted),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Koneksi kabel USB (<10 ms, 12-20 Mbps): colok kabel lalu aktifkan Personal Hotspot (USB Only) atau USB Tethering.',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            fontSize: 12,
                          ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),
            BrutalButton(
              label: 'Preview Studio Offline',
              icon: Icons.videocam_outlined,
              small: true,
              expanded: true,
              variant: BrutalVariant.ghost,
              onPressed: () {
                final fallbackTelemetry =
                    widget.loopback ?? RustBridge.loopbackSelfTest();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => StageScreen(telemetry: fallbackTelemetry),
                  ),
                );
              },
            ),
          ],
        ),
        ),
      ),
    );
  }
}
