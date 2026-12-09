import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/features/chat/presentation/widgets/chat_audio_attachment_player.dart';

void main() {
  test('uses the recorded waveform when present', () {
    final bars = voiceWaveformFromMetadata({
      'waveform': List<int>.generate(48, (i) => i.isEven ? 90 : 10),
    });
    expect(bars, isNotNull);
    expect(bars!.length, 34);
    expect(bars.every((v) => v >= 0.12 && v <= 1.0), isTrue);
    expect(bars.reduce((a, b) => a > b ? a : b), closeTo(1.0, 0.001));
  });

  test('falls back for older voice notes', () {
    expect(voiceWaveformFromMetadata(null), isNull);
    expect(voiceWaveformFromMetadata({'durationMs': 1200}), isNull);
    expect(voiceWaveformFromMetadata({'waveform': 'bad'}), isNull);
  });
}
