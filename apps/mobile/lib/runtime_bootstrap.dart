import 'models.dart';

/// Native installation snapshots are authoritative; progress is never simulated.
class RuntimeBootstrap {
  const RuntimeBootstrap(this.data);
  final JsonMap data;
  String get state => data['state'] as String? ?? 'not_installed';
  String get phase => data['phase'] as String? ?? state;
  String get message => data['message'] as String? ?? '';
  String? get errorCode => data['errorCode'] as String?;
  String? get installedVersion => data['installedVersion'] as String?;
  int? _bytes(String key) => (data[key] as num?)?.toInt();
  int get bytes => _bytes('bytes') ?? 0;
  int get totalBytes => _bytes('totalBytes') ?? 0;
  int? get availableBytes => _bytes('availableBytes');
  int? get requiredBytes => _bytes('requiredBytes') ?? _bytes('unpackedBytes');
  double? get progress {
    final value = (data['progress'] as num?)?.toDouble();
    return value == null || !value.isFinite ? null : value.clamp(0.0, 1.0);
  }

  bool get ready => state == 'ready';
  bool get installing =>
      const ['checking', 'extracting', 'verifying'].contains(state);
}
