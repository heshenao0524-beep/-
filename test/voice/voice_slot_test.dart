import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/voice_slot.dart';
import 'package:flutter_test/flutter_test.dart';

SlotRequest req(int id, ObservationPriority p, {DateTime? expiresAt}) =>
    SlotRequest(
      id: id,
      priority: p,
      createdAt: DateTime(2026, 11, 26),
      expiresAt: expiresAt,
    );

void main() {
  test('empty slot can be acquired', () {
    final slot = VoiceSlot();
    final r = req(1, ObservationPriority.normal);
    expect(slot.canPreempt(r), isTrue);
    expect(slot.acquire(r), isNull);
    expect(slot.active?.id, 1);
  });

  test('new normal request replaces the current normal one', () {
    final slot = VoiceSlot()..acquire(req(1, ObservationPriority.normal));
    final next = req(2, ObservationPriority.high);
    expect(slot.canPreempt(next), isTrue);
    expect(slot.acquire(next)?.id, 1);
    expect(slot.active?.id, 2);
  });

  test('safety is not interrupted by counting', () {
    final slot = VoiceSlot()..acquire(req(1, ObservationPriority.safety));
    expect(slot.canPreempt(req(2, ObservationPriority.normal)), isFalse);
    expect(slot.canPreempt(req(3, ObservationPriority.high)), isFalse);
    expect(slot.canPreempt(req(4, ObservationPriority.safety)), isTrue);
  });

  test('release only frees the same request', () {
    final slot = VoiceSlot()..acquire(req(2, ObservationPriority.normal));
    slot.release(1);
    expect(slot.active?.id, 2);
    slot.release(2);
    expect(slot.active, isNull);
  });

  test('expiry check', () {
    final r = req(
      1,
      ObservationPriority.normal,
      expiresAt: DateTime(2026, 11, 26, 0, 0, 1),
    );
    expect(r.isExpired(DateTime(2026, 11, 26, 0, 0, 0)), isFalse);
    expect(r.isExpired(DateTime(2026, 11, 26, 0, 0, 2)), isTrue);
    expect(
      req(2, ObservationPriority.normal).isExpired(DateTime(2030)),
      isFalse,
    );
  });

  test('a rep count does not cut off her answer to him', () {
    // 真机反馈：教练为了报数把正在说的话掐掉。
    final slot = VoiceSlot();
    final answer = SlotRequest(
      id: 1,
      priority: ObservationPriority.high,
      createdAt: DateTime(2026),
    );
    final count = SlotRequest(
      id: 2,
      priority: ObservationPriority.normal,
      createdAt: DateTime(2026),
    );
    slot.acquire(answer);
    expect(slot.canPreempt(count), isFalse);
  });

  test('her answer can replace a rep count, and safety beats everything', () {
    final slot = VoiceSlot();
    slot.acquire(
      SlotRequest(
        id: 1,
        priority: ObservationPriority.normal,
        createdAt: DateTime(2026),
      ),
    );
    expect(
      slot.canPreempt(
        SlotRequest(
          id: 2,
          priority: ObservationPriority.high,
          createdAt: DateTime(2026),
        ),
      ),
      isTrue,
    );
    slot.acquire(
      SlotRequest(
        id: 3,
        priority: ObservationPriority.high,
        createdAt: DateTime(2026),
      ),
    );
    expect(
      slot.canPreempt(
        SlotRequest(
          id: 4,
          priority: ObservationPriority.safety,
          createdAt: DateTime(2026),
        ),
      ),
      isTrue,
    );
  });

  group('a plain turn never cuts off a sentence she is saying', () {
    test('a plain rep does not replace a plain reply', () {
      final slot = VoiceSlot()..acquire(req(1, ObservationPriority.normal));
      expect(slot.canPreempt(req(2, ObservationPriority.normal)), isFalse);
    });

    test('nor a reply to him', () {
      final slot = VoiceSlot()..acquire(req(1, ObservationPriority.high));
      expect(slot.canPreempt(req(2, ObservationPriority.normal)), isFalse);
    });

    test('but what he says to her still replaces her chatter', () {
      final slot = VoiceSlot()..acquire(req(1, ObservationPriority.normal));
      expect(slot.canPreempt(req(2, ObservationPriority.high)), isTrue);
    });

    test('a reply that never ended does not block the plain turns forever', () {
      final slot = VoiceSlot()..acquire(req(1, ObservationPriority.normal));
      final later = SlotRequest(
        id: 2,
        priority: ObservationPriority.normal,
        createdAt: DateTime(2026, 11, 26).add(VoiceSlot.staleAfter * 2),
      );
      expect(slot.canPreempt(later), isTrue);
    });

    test('an empty slot takes a plain turn', () {
      expect(
        VoiceSlot().canPreempt(req(1, ObservationPriority.normal)),
        isTrue,
      );
    });
  });
}
