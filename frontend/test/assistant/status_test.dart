import 'package:flutter_test/flutter_test.dart';
import 'package:tempo/src/api/api_exception.dart';
import 'package:tempo/src/assistant/status.dart';

void main() {
  group('AssistantStatus.tryParse', () {
    test('reads what the server sends when the assistant is on', () {
      final s = AssistantStatus.tryParse({
        'enabled': true,
        'provider': 'gemini',
        'model': 'gemini-3.8-flash',
        'health': 'ok',
        'messages_left_today': 148,
        'limits': {
          'messages_per_minute': 12,
          'messages_per_day': 150,
          'message_chars': 2000,
        },
      })!;
      expect(s.enabled, isTrue);
      expect(s.health, 'ok');
      expect(s.messagesLeftToday, 148);
      expect(s.messageChars, 2000);
      expect(s.isOn, isTrue);
      expect(s.quotaExhausted, isFalse);
    });

    test('reads the reset time of a used up day', () {
      final s = AssistantStatus.tryParse({
        'enabled': true,
        'health': 'quota_exhausted',
        'reset_at': '2026-12-05T08:00:00Z',
        'messages_left_today': 0,
        'limits': {'message_chars': 2000},
      })!;
      expect(s.quotaExhausted, isTrue);
      expect(s.isOn, isTrue, reason: 'the tab stays, with the reset time');
      expect(s.resetAt, DateTime.utc(2026, 12, 5, 8));
    });

    test('off is off', () {
      final s = AssistantStatus.tryParse({
        'enabled': false,
        'health': 'off',
        'messages_left_today': 0,
        'limits': {},
      })!;
      expect(s.isOn, isFalse);
    });

    test('enabled with health off is still off', () {
      final s = AssistantStatus.tryParse({'enabled': true, 'health': 'off'})!;
      expect(s.isOn, isFalse);
    });

    test('a body that is not an object is not a status', () {
      expect(AssistantStatus.tryParse([1]), isNull);
      expect(AssistantStatus.tryParse(null), isNull);
    });

    test('a message limit the server left out falls back to 2,000', () {
      final s = AssistantStatus.tryParse({'enabled': true, 'health': 'ok'})!;
      expect(s.messageChars, 2000);
    });
  });

  group('assistantTabVisible', () {
    final on = AssistantStatus.tryParse({'enabled': true, 'health': 'ok'})!;
    final off = AssistantStatus.tryParse({'enabled': false, 'health': 'off'})!;
    final spent = AssistantStatus.tryParse({
      'enabled': true,
      'health': 'quota_exhausted',
    })!;

    test('shown when the server says the assistant is on', () {
      expect(assistantTabVisible(status: on), isTrue);
    });

    test('shown when the daily limit is used up, so the reset time shows', () {
      expect(assistantTabVisible(status: spent), isTrue);
    });

    test('hidden when the server says it is off or not set up', () {
      expect(assistantTabVisible(status: off), isFalse);
    });

    test('hidden on a server that has no assistant (404)', () {
      expect(
        assistantTabVisible(error: const HttpStatusException(404)),
        isFalse,
      );
    });

    test(
      'hidden when the server answers that the assistant is unavailable',
      () {
        expect(
          assistantTabVisible(error: const HttpStatusException(503)),
          isFalse,
        );
      },
    );

    test('hidden on a first launch that cannot reach the server', () {
      expect(
        assistantTabVisible(error: NetworkException(Uri.parse('http://x'))),
        isFalse,
      );
    });

    test('an unreachable server keeps whatever the tab was before', () {
      final down = NetworkException(Uri.parse('http://x'));
      expect(assistantTabVisible(error: down, lastKnown: true), isTrue);
      expect(assistantTabVisible(error: down, lastKnown: false), isFalse);
      expect(
        assistantTabVisible(
          error: ApiTimeoutException(Uri.parse('http://x')),
          lastKnown: true,
        ),
        isTrue,
      );
    });

    test('a server error on the status call keeps the last known answer', () {
      expect(
        assistantTabVisible(
          error: const HttpStatusException(500),
          lastKnown: true,
        ),
        isTrue,
      );
    });

    test('a fresh answer beats the last known one', () {
      expect(assistantTabVisible(status: off, lastKnown: true), isFalse);
      expect(assistantTabVisible(status: on, lastKnown: false), isTrue);
    });
  });

  group('consent', () {
    test('is asked for until it has been accepted', () {
      expect(needsConsent(accepted: null, current: 1), isTrue);
    });

    test('is not asked for again once accepted', () {
      expect(needsConsent(accepted: 1, current: 1), isFalse);
    });

    test('is asked for again when the server changes the text', () {
      expect(needsConsent(accepted: 1, current: 2), isTrue);
    });

    test('parses the server text', () {
      final c = AssistantConsent.tryParse({
        'version': 1,
        'recipient': 'Google',
        'text': 'To answer...',
        'sent': ['a', 'b'],
        'not_sent': ['c'],
      })!;
      expect(c.version, 1);
      expect(c.recipient, 'Google');
      expect(c.text, 'To answer...');
      expect(c.sent, ['a', 'b']);
      expect(c.notSent, ['c']);
    });

    test('text from the server is required', () {
      expect(AssistantConsent.tryParse({'version': 1}), isNull);
      expect(AssistantConsent.tryParse({'version': 1, 'text': '  '}), isNull);
    });

    test('parses the short note the screen opens with', () {
      final c = AssistantConsent.tryParse({
        'version': 2,
        'recipient': 'Google',
        'text': 'To answer...',
        'summary': 'Your messages go to Gemini.',
        'warning': 'Google may read it.',
        'sent_short': 'Your messages.',
        'not_sent_short': 'Your music.',
        'sent': ['a'],
        'not_sent': ['c'],
      })!;
      expect(c.version, 2);
      expect(c.summary, 'Your messages go to Gemini.');
      expect(c.warning, 'Google may read it.');
      expect(c.sentShort, 'Your messages.');
      expect(c.notSentShort, 'Your music.');
      expect(c.text, 'To answer...');
      expect(c.sent, ['a']);
      expect(c.notSent, ['c']);
    });

    test('a null warning stays null', () {
      final c = AssistantConsent.tryParse({
        'version': 2,
        'text': 'To answer...',
        'summary': 'Your messages go to Gemini.',
        'warning': null,
        'sent_short': 'Your messages.',
        'not_sent_short': 'Your music.',
      })!;
      expect(c.warning, isNull);
      expect(c.summary, isNotNull);
    });

    test('blank or wrong-typed short fields are read as missing', () {
      final c = AssistantConsent.tryParse({
        'version': 2,
        'text': 'To answer...',
        'summary': '',
        'warning': '   ',
        'sent_short': 7,
        'not_sent_short': '\n',
      })!;
      expect(c.summary, isNull);
      expect(c.warning, isNull);
      expect(c.sentShort, isNull);
      expect(c.notSentShort, isNull);
    });

    test('an older server that sends none of them is still valid', () {
      final c = AssistantConsent.tryParse({
        'version': 1,
        'recipient': 'Google',
        'text': 'To answer...',
        'sent': ['a'],
        'not_sent': ['c'],
      })!;
      expect(c.text, 'To answer...');
      expect(c.summary, isNull);
      expect(c.warning, isNull);
      expect(c.sentShort, isNull);
      expect(c.notSentShort, isNull);
      expect(c.sent, ['a']);
      expect(c.notSent, ['c']);
    });

    test('the short fields do not stand in for the text', () {
      expect(
        AssistantConsent.tryParse({'summary': 'Short.', 'sent_short': 'x'}),
        isNull,
      );
    });
  });
}
