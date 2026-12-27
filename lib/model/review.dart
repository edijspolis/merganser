part of 'forge.dart';

// What there is to say about a pull request, and how it gets merged.

/// A line of a changed file, by its number after the change or, when [old], before it.
class Spot {
  const Spot(this.path, this.line, {this.old = false});
  final String path;

  /// 0 when it is about the whole file.
  final int line;
  final bool old;

  String get words => line == 0 ? path : '$path, ${old ? 'old ' : ''}line $line';
}

/// Something someone wrote, with the answers to it.
class Talk {
  const Talk(this.remarks, {this.id, this.spot, this.outdated = false, this.resolved, this.verdict = false});
  final List<Remark> remarks;

  /// What answers go to. Without it, there is no answering this one.
  final String? id;
  final Spot? spot;

  /// The lines it is about have changed since.
  final bool outdated;

  /// Whether it is settled. Nothing, when the server doesn't say.
  final bool? resolved;

  /// It came with an approval or the opposite of one.
  final bool verdict;

  int get time => remarks.first.time;
}

/// A line to write about, with its numbers before and after the change; 0 where it doesn't exist.
class Line {
  const Line({required this.path, required this.oldPath, required this.oldNo, required this.newNo});
  final String path, oldPath;
  final int oldNo, newNo;

  Spot get spot => newNo > 0 ? Spot(path, newNo) : Spot(path, oldNo, old: true);
}

enum MergeWay {
  merge('With a merge commit', 'Keeps every commit and joins them with one more'),
  squash('Squashed into one commit', 'Everything in it becomes a single commit'),
  rebase('Without a merge commit', 'Puts its commits on top, one by one');

  const MergeWay(this.title, this.about);
  final String title, about;
}

/// Where a pull request stands.
class Standing {
  const Standing({
    required this.topic,
    required this.approved,
    required this.against,
    required this.mayApprove,
    required this.mayMerge,
    required this.ready,
    required this.hint,
    required this.ways,
    required this.leaves,
    required this.start,
    required this.base,
  });

  /// The way it is now.
  final Topic topic;

  /// Who approved it, and who wants changes.
  final List<String> approved, against;
  final bool mayApprove, mayMerge;

  /// False when merging can't work.
  final bool ready;

  /// What stands in the way of merging, or may.
  final String hint;
  final List<MergeWay> ways;

  /// What happens to its branch after merging. Nothing, when you can't choose.
  final bool? leaves;

  /// What GitLab wants to hear about the version that a comment is about.
  final String start, base;
}

/// Reads up to 500 of something.
Future<List<Map<String, dynamic>>> _every(_Line line, String path) async {
  final all = <Map<String, dynamic>>[];
  for (var page = 1; page <= 5; page++) {
    final some = _list(await line.get(path, {'per_page': '100', 'page': '$page'}));
    all.addAll(some);
    if (some.length < 100) break;
  }
  return all;
}

String _who(Object? o) => _text(_map(o)['login'] ?? _map(o)['username'], 'someone');

/// What people wrote about a pull request or an issue, oldest first.
Future<List<Talk>> talks(Access a, Topic t) => _talk(a, (line) async {
  final at = line.at(t.place.path), all = <Talk>[];
  if (a.kind == ForgeKind.gitHub) {
    for (final c in await _every(line, '$at/issues/${t.number}/comments')) {
      all.add(Talk([Remark(_who(c['user']), _text(c['body']), _time(c['created_at']))]));
    }
    if (t.request != null) {
      for (final r in await _every(line, '$at/pulls/${t.number}/reviews')) {
        final verdict = switch (_text(r['state'])) {
          'APPROVED' => 'approved it',
          'CHANGES_REQUESTED' => 'wants changes',
          _ => '',
        };
        // comments on lines come with an empty one
        if (verdict.isEmpty && _text(r['body']).isEmpty || r['state'] == 'PENDING') continue;
        all.add(Talk([Remark(_who(r['user']), _text(r['body']), _time(r['submitted_at']), verdict: verdict)], verdict: verdict.isNotEmpty));
      }
      final threads = <int, List<Map<String, dynamic>>>{};
      for (final c in await _every(line, '$at/pulls/${t.number}/comments')) {
        (threads[_number(c['in_reply_to_id'] ?? c['id'])] ??= []).add(c);
      }
      for (final MapEntry(key: id, value: some) in threads.entries) {
        final c = some.first, now = _number(c['line']), whole = c['subject_type'] == 'file';
        all.add(
          Talk(
            [for (final c in some) Remark(_who(c['user']), _text(c['body']), _time(c['created_at']))],
            id: '$id',
            spot: Spot(_text(c['path']), whole ? 0 : (now > 0 ? now : _number(c['original_line'])), old: c['side'] == 'LEFT'),
            outdated: now == 0 && !whole,
          ),
        );
      }
    }
  } else {
    for (final d in await _every(line, '$at/${t.request == null ? 'issues' : 'merge_requests'}/${t.number}/discussions')) {
      final notes = _list(d['notes']).where((n) => n['system'] != true).toList();
      if (notes.isEmpty) continue;
      final n = notes.first, where = _map(n['position']), after = _number(where['new_line']);
      all.add(
        Talk(
          [for (final n in notes) Remark(_who(n['author']), _text(n['body']), _time(n['created_at']))],
          id: d['individual_note'] == true ? null : _text(d['id']),
          spot: where.isEmpty ? null : Spot(_text(where['new_path'] ?? where['old_path']), after > 0 ? after : _number(where['old_line']), old: after == 0 && where['old_line'] != null),
          outdated: where.isNotEmpty && _text(where['head_sha']) != t.request?.head,
          resolved: n['resolvable'] == true ? n['resolved'] == true : null,
        ),
      );
    }
  }
  return all..sort((x, y) => x.time - y.time);
});

/// Where a pull request stands, as the one who is signed in sees it.
Future<Standing> standing(Access a, Topic t, String you) => _talk(a, (line) => a.kind == ForgeKind.gitHub ? _onGitHub(line, t, you) : _onGitLab(line, t));

/// Asks again while the server is still finding out whether it can be merged.
Future<Map<String, dynamic>> _settled(_Line line, String path, bool Function(Map<String, dynamic>) unsure) async {
  for (var n = 0; ; n++) {
    final it = _map(await line.get(path));
    if (n == 3 || !unsure(it)) return it;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
}

Future<Standing> _onGitHub(_Line line, Topic t, String you) async {
  final at = line.at(t.place.path);
  final it = await _settled(line, '$at/pulls/${t.number}', (p) => p['state'] == 'open' && p['mergeable'] == null);
  final project = _map(await line.get(at)), last = <String, String>{};
  for (final r in await _every(line, '$at/pulls/${t.number}/reviews')) {
    final state = _text(r['state']);
    // a mere comment doesn't change what someone said before
    if (state == 'APPROVED' || state == 'CHANGES_REQUESTED' || state == 'DISMISSED') last[_who(r['user'])] = state;
  }
  final now = _gitHubTopic(t.place, it, issues: false), r = now.request!, open = now.state == TopicState.open;
  final how = _text(it['mergeable_state']), clash = it['mergeable'] == false || how == 'dirty';
  final own = r.home != null && (r.home == t.place.path || r.home!.toLowerCase().startsWith('${you.toLowerCase()}/'));
  return Standing(
    topic: now,
    approved: [
      for (final e in last.entries)
        if (e.value == 'APPROVED') e.key,
    ],
    against: [
      for (final e in last.entries)
        if (e.value == 'CHANGES_REQUESTED') e.key,
    ],
    mayApprove: (open || now.state == TopicState.draft) && now.who != you,
    mayMerge: _map(project['permissions'])['push'] == true && (open || now.state == TopicState.draft),
    ready: open && !clash,
    hint: switch (how) {
      _ when now.state == TopicState.draft => 'It is a draft, and those can\'t be merged.',
      _ when !open => '',
      _ when clash => _clash(r),
      'blocked' => 'The rules of ${t.place.path} aren\'t met yet. It may need approvals or checks.',
      'behind' => 'Its branch lacks the newest commits of ${r.into}, and ${t.place.path} may insist on them.',
      'unstable' => 'Not all of its checks passed.',
      _ => '',
    },
    ways: [
      for (final (w, key) in const [(MergeWay.merge, 'allow_merge_commit'), (MergeWay.squash, 'allow_squash_merge'), (MergeWay.rebase, 'allow_rebase_merge')])
        if (project[key] != false) w,
    ],
    leaves: own && project['delete_branch_on_merge'] != true && r.from != _text(project['default_branch']) ? true : null,
    start: '',
    base: '',
  );
}

String _clash(Proposal r) => 'It changes the same lines as ${r.into}. Switch to it, merge ${r.into} into it and push, then it can be merged.';

Future<Standing> _onGitLab(_Line line, Topic t) async {
  final at = line.at(t.place.path), one = '$at/merge_requests/${t.number}';
  String how(Map<String, dynamic> m) => _text(m['detailed_merge_status'] ?? m['merge_status']);
  final it = await _settled(line, one, (m) => m['state'] == 'opened' && const {'unchecked', 'checking', 'preparing', 'approvals_syncing', 'cannot_be_merged_recheck'}.contains(how(m)));
  final project = _map(await line.get(at)), said = line.a.token == null ? const <String, dynamic>{} : _map(await line.get('$one/approvals')), refs = _map(it['diff_refs']);
  var against = const <Map<String, dynamic>>[];
  try {
    if (line.a.token != null) against = _list(await line.get('$one/reviewers')).where((r) => r['state'] == 'requested_changes').toList();
  } on ForgeTrouble catch (e) {
    // older ones don't know about that
    if (e.kind == ForgeProblem.limited || e.kind == ForgeProblem.offline) rethrow;
  }
  final now = _gitLabTopic(t.place, it, issues: false), r = now.request!, open = now.state == TopicState.open || now.state == TopicState.draft;
  final state = how(it), squash = _text(project['squash_option']), clash = state == 'conflict' || state == 'cannot_be_merged' || it['has_conflicts'] == true;
  return Standing(
    topic: now,
    approved: [for (final p in _list(said['approved_by'])) _who(p['user'])],
    against: [for (final p in against) _who(p['user'])],
    mayApprove: open && said['user_can_approve'] == true && said['user_has_approved'] != true,
    mayMerge: open && _map(it['user'])['can_merge'] == true,
    ready: now.state == TopicState.open && !clash,
    hint: switch (state) {
      _ when !open => '',
      _ when now.state == TopicState.draft => 'It is a draft, and those can\'t be merged.',
      _ when clash => _clash(r),
      'mergeable' || 'can_be_merged' || 'unchecked' || 'checking' || 'preparing' || 'approvals_syncing' || 'cannot_be_merged_recheck' || '' => '',
      'ci_must_pass' => 'Its checks have to pass first.',
      'ci_still_running' => 'Its checks are still running.',
      'discussions_not_resolved' => 'All threads have to be resolved first.',
      'not_approved' => 'Someone has to approve it first.',
      'requested_changes' => 'Someone wants changes first.',
      'need_rebase' => 'It has to be rebased onto ${r.into} first.',
      _ => 'The rules of ${t.place.path} aren\'t met yet.',
    },
    ways: [if (squash != 'always') project['merge_method'] == 'ff' ? MergeWay.rebase : MergeWay.merge, if (squash != 'never') MergeWay.squash],
    leaves: r.from == _text(project['default_branch']) ? null : it['force_remove_source_branch'] != true,
    start: _text(refs['start_sha']),
    base: _text(refs['base_sha']),
  );
}

String _askOne(_Line line, Topic t) => '${line.at(t.place.path)}/${t.request == null ? 'issues' : (line.a.kind == ForgeKind.gitHub ? 'pulls' : 'merge_requests')}/${t.number}';

/// Writes a comment. [head] is the commit it is about, when it is about a [spot].
Future<void> comment(Access a, Topic t, String text, {Line? spot, String head = '', Standing? now}) => _talk(a, (line) async {
  final one = _askOne(line, t);
  if (spot == null) {
    // to GitHub, this is the same for a pull request
    await line.post(a.kind == ForgeKind.gitHub ? '${line.at(t.place.path)}/issues/${t.number}/comments' : '$one/notes', {'body': text});
  } else if (a.kind == ForgeKind.gitHub) {
    await line.post('$one/comments', {'body': text, 'commit_id': head, 'path': spot.path, 'line': spot.spot.line, 'side': spot.spot.old ? 'LEFT' : 'RIGHT'});
  } else {
    await line.post('$one/discussions', {
      'body': text,
      'position': {
        'position_type': 'text',
        'base_sha': now!.base,
        'start_sha': now.start,
        'head_sha': head,
        'old_path': spot.oldPath,
        'new_path': spot.path,
        if (spot.oldNo > 0) 'old_line': spot.oldNo,
        if (spot.newNo > 0) 'new_line': spot.newNo,
      },
    });
  }
});

/// Answers one that has an id.
Future<void> answer(Access a, Topic t, Talk to, String text) => _talk(a, (line) async {
  final one = _askOne(line, t);
  await line.post(a.kind == ForgeKind.gitHub ? '$one/comments/${to.id}/replies' : '$one/discussions/${to.id}/notes', {'body': text});
});

/// Settles a thread on GitLab, or opens it again.
Future<void> resolve(Access a, Topic t, Talk it, bool resolved) => _talk(a, (line) async => await line.put('${_askOne(line, t)}/discussions/${it.id}', {'resolved': resolved}));

/// Approves this very version of a pull request, or asks for changes, which only GitHub knows.
Future<void> review(Access a, Topic t, {required bool approve, String text = ''}) => _talk(a, (line) async {
  final one = _askOne(line, t), head = t.request!.head;
  if (a.kind == ForgeKind.gitHub) {
    await line.post('$one/reviews', {'event': approve ? 'APPROVE' : 'REQUEST_CHANGES', 'commit_id': head, if (text.isNotEmpty) 'body': text});
    return;
  }
  try {
    await line.post('$one/approve', {'sha': head});
  } on ForgeTrouble catch (e) {
    // that is how it says so
    if (e.kind == ForgeProblem.signIn) throw ForgeTrouble(ForgeProblem.denied, '${a.host} doesn\'t let you approve this one.');
    rethrow;
  }
  if (text.isNotEmpty) await line.post('$one/notes', {'body': text});
});

/// Merges this very version of a pull request. Returns what went wrong afterwards, which is only about its branch.
Future<String> mergeRequest(Access a, Topic t, MergeWay way, {required bool dropBranch}) => _talk(a, (line) async {
  final one = _askOne(line, t), r = t.request!;
  try {
    await line.put('$one/merge', a.kind == ForgeKind.gitHub ? {'merge_method': way.name, 'sha': r.head} : {'squash': way == MergeWay.squash, 'should_remove_source_branch': dropBranch, 'sha': r.head});
  } on ForgeTrouble catch (e) {
    if (a.kind == ForgeKind.gitLab && e.kind == ForgeProblem.signIn) throw ForgeTrouble(ForgeProblem.denied, '${a.host} doesn\'t let you merge this one.');
    rethrow;
  }
  if (a.kind == ForgeKind.gitLab || !dropBranch) return '';
  try {
    await line.delete('${line.at(r.home!)}/git/refs/heads/${r.from.split('/').map(Uri.encodeComponent).join('/')}');
  } on ForgeTrouble catch (e) {
    // someone or something was faster
    if (!e.message.contains('does not exist')) return e.message;
  }
  return '';
});
