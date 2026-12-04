/// Thin wrapper around the generated flutter_rust_bridge v2 bindings.
///
/// Protocol, pairing and state logic stays in Rust; Dart only receives DTOs.
library;

import '../src/bridge/generated/api.dart' as generated;
import '../src/bridge/generated/frb_generated.dart';

class RustBridge {
  const RustBridge._();

  static Future<void> init() => RustLib.init();

  static generated.HealthReportDto healthCheck() => generated.healthCheck();

  static generated.SessionConfigDto defaultConfig() => generated.defaultSessionConfig();

  static generated.SessionConfigDto softwareConfig() => generated.softwareSessionConfig();

  static generated.TelemetryDto loopbackSelfTest() => generated.loopbackSelfTest();

  static bool protocolRoundTripOk() => generated.bincodeRoundTripOk();

  static Future<generated.PairingResultDto> pairWithHost({
    required String uri,
    required String pin,
    required String pubkey,
  }) =>
      generated.pairWithHost(uri: uri, pin: pin, pubkey: pubkey);

  static Future<generated.PairingResultDto> pairWithQr({
    required String uri,
    required String pubkey,
  }) =>
      generated.pairWithQr(uri: uri, pubkey: pubkey);

  static Future<generated.PairingResultDto> pairWithPin({
    required String ip,
    required int port,
    required String pin,
    required String pubkey,
  }) =>
      generated.pairWithPin(ip: ip, port: port, pin: pin, pubkey: pubkey);

  static generated.QrPayloadDto decodePairingUri(String uri) =>
      generated.decodePairingUri(uri: uri);

  static Future<List<generated.DeviceDto>> discoverHosts({
    int timeoutMs = 2500,
  }) =>
      generated.discoverHosts(timeoutMs: timeoutMs);
}
