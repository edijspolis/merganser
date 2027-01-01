import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/model/names.dart';
import 'package:merganser/model/settings.dart';
import 'package:merganser/model/words.dart';

void main() {
  test('settings survive, and a broken file is set aside', () {
    final folder = Directory.systemTemp.createTempSync('merganser');
    addTearDown(() => folder.deleteSync(recursive: true));
    final where = '${folder.path}/deep/down';
    final a = Settings(where)..load();
    expect(a.last, null);
    a
      ..remember('/code/one')
      ..remember('/code/two')
      ..sideBySide = true
      ..rows = FileRows.folders
      ..people.add(const Alias('Ann', 'ann@work.example', ['github.com/acme']))
      ..named['/code/one'] = 'Ann <ann@work.example>'
      ..drafts['/code/one'] = 'Half a "thought"\n'
      ..saveNow();
    final b = Settings(where)..load();
    expect((b.last, b.sideBySide, b.rows, b.stillWater), ('/code/two', true, FileRows.folders, false));
    expect(b.repositories.map((r) => r.path), containsAll(['/code/one', '/code/two']));
    expect((b.people.single.text, b.people.single.places.single, b.named.length), ('Ann <ann@work.example>', 'github.com/acme', 1));
    expect(b.drafts['/code/one'], 'Half a "thought"\n');
    File('$where/settings.json').writeAsStringSync('{"repositories": 3');
    final c = Settings(where)..load();
    expect(c.repositories, isEmpty);
    expect(File('$where/settings.json.broken').existsSync(), true);
  });

  test('there is a usual place for them', () {
    expect(Settings.usualFolder().toLowerCase(), contains('merganser'));
  });

  test('says when', () {
    int back(Duration d) => DateTime.now().subtract(d).millisecondsSinceEpoch ~/ 1000;
    expect(ago(back(const Duration(seconds: 5))), 'just now');
    expect(ago(back(const Duration(minutes: 12))), '12 min ago');
    expect(ago(back(const Duration(hours: 1))), '1 hour ago');
    expect(ago(DateTime(2019, 3, 9, 12).millisecondsSinceEpoch ~/ 1000), '9 March 2019');
  });
}
