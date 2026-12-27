import 'package:flutter_test/flutter_test.dart';
import 'package:absorb/services/librarian_service.dart';

void main() {
  group('LibrarianService helpers', () {
    test('parses absorb:// and legacy absseries:// item deep links', () {
      expect(
        LibrarianService.parseItemDeepLink(Uri.parse('absorb://item/li_12345')),
        'li_12345',
      );
      expect(
        LibrarianService.parseItemDeepLink(Uri.parse('absseries://item/li_abc%201')),
        'li_abc 1',
      );
      expect(
        LibrarianService.parseItemDeepLink(Uri.parse('absorb://setup/token')),
        isNull,
      );
      expect(
        LibrarianService.parseItemDeepLink(Uri.parse('https://example.com/item/1')),
        isNull,
      );
    });

    test('formats book line and initials cleanly', () {
      expect(
        librarianBookLine({
          'author': 'Brandon Sanderson',
          'series': 'Stormlight Archive',
          'series_num': 5,
          'year': 2024,
        }),
        'Brandon Sanderson · Stormlight Archive #5 · 2024',
      );
      expect(librarianInitials('The Way of Kings'), 'WO');
      expect(librarianPercent(42.6), 43);
      expect(librarianPercent(140), 100);
      expect(librarianPercent(-5), 0);
    });

    test('converts epoch seconds, ms, and ISO timestamps', () {
      expect(librarianToMs(1700000000), 1700000000000);
      expect(librarianToMs(1700000000123), 1700000000123);
      expect(librarianToMs('2026-01-01T00:00:00Z'), greaterThan(1700000000000));
      expect(librarianToMs(null), 0);
    });

    test('builds ntfy link from notification feed', () {
      final svc = LibrarianService();
      expect(
        svc.ntfyLink({
          'ntfy_server': 'https://ntfy.sh',
          'ntfy_topic': 'my-secret-topic',
        }),
        'ntfy://ntfy.sh/my-secret-topic?display=Audiobooks',
      );
      expect(
        svc.ntfyLink({
          'ntfy_server': 'http://100.104.220.114:8080',
          'ntfy_topic': 'books',
        }),
        'ntfy://100.104.220.114:8080/books?display=Audiobooks&secure=false',
      );
    });
  });
}
