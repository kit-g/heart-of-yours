part of '../api.dart';

/// The most the server sends on one page of templates.
const _templatePage = 100;

/// The most pages of templates read in one go: ten thousand templates.
const _templatePagesAtMost = 100;

/// Templates and their folders, and sharing a folder.
mixin _TemplateRoutes on Requests, _ExerciseNaming implements ApiTemplateFolderService, RemoteTemplateService {
  /// True once deleted; a failure is thrown.
  @override
  Future<bool> deleteTemplate(String templateId) async {
    await delete(Router.template(templateId));
    return true;
  }

  /// Every page of the account's templates, a program's sessions among them.
  /// The list is paged, thirty to a page unless asked for more: a first page
  /// alone left everything after it off the device, so a program whose
  /// sessions sorted past it showed none. A failure on any page is thrown,
  /// never answered as fewer templates.
  ///
  /// The pages are read without a snapshot: a template whose order changed
  /// between two of them can come back on both, and is kept once, as the
  /// later page has it.
  @override
  Future<Iterable<Template>?> getTemplates() async {
    final pages = await _templatePages().toList();
    final byId = {
      for (final page in pages)
        // one with no id is never the same as another: [_readable] decides
        for (final json in page)
          switch (json) {
            {'id': final String id} => id,
            _ => Object(),
          }: json,
    };
    return _readable(_namedAll(byId.values.toList(), counts: true), Template.fromJson);
  }

  /// The list's pages in turn, until one has no cursor onward. A cursor that
  /// does not move on, or more pages than any account holds, ends it: a
  /// launch that asks for the same page forever never finishes.
  Stream<List> _templatePages() async* {
    String? cursor;
    for (var count = 0; count < _templatePagesAtMost; count++) {
      final (page, json) = _listIn(
        await get(Router.templates, query: {'limit': '$_templatePage', ...?_cursor(cursor)}),
        'templates',
        from: Router.templates,
      );
      yield page;
      switch (json['cursor']) {
        case final String next when next.isNotEmpty && page.isNotEmpty && next != cursor:
          cursor = next;
        default:
          return;
      }
    }
  }

  /// One of the account's templates: a session of a program a push named
  /// (#567). A [ServerRefusal] when the server has none by that id.
  Future<Template> getTemplate(String templateId) async {
    final (json, _) = await get(Router.template(templateId));
    return Template.fromJson(_named(json));
  }

  @override
  Future<Template> saveTemplate(Template template) async {
    return (await replayTemplate(template)).row;
  }

  /// See [replayWorkout]. Two templates may share a name — no name match here.
  ///
  /// The folder goes as a top-level `folderId`, the one key a create reads it
  /// from: `toMap()` only nests the folder, which the server passes over, and
  /// a copy made inside a folder (#262) would land unfiled.
  Future<({Template row, bool created})> replayTemplate(Template template) async {
    final body = <String, dynamic>{...template.toMap(), 'folderId': ?template.folderId};
    final (json, created) = _created(await post(Router.templates, body: _withClientId(body)));
    return (row: Template.fromJson(_named(json)), created: created);
  }

  /// A session of a coach's copy says which revision the edit started from
  /// ([baseRevision]) and names the edit ([changeId]), as [editProgram] does
  /// (#558): `409 program_changed` when the coach changed it since.
  @override
  Future<Template> editTemplate(Template template, {int? baseRevision, String? changeId}) async {
    final (json, _) = await put(
      Router.template(template.id),
      body: {...template.toMap(), 'baseRevision': ?baseRevision, 'changeId': ?changeId},
    );
    return Template.fromJson(_named(json));
  }

  /// Files [template] into [folderId], or unfiles it when null.
  ///
  /// A dedicated call rather than [editTemplate] because `template.toMap()`
  /// carries no `folderId` key — the server reads its absence as "leave the
  /// filing alone" — and because the PUT is a full replace, the body must be
  /// the whole template, not the one changed field.
  Future<Template> moveTemplate(Template template, {required String? folderId}) async {
    final (json, _) = await put(
      Router.template(template.id),
      body: {
        ...template.toMap(),
        'folderId': folderId,
      },
    );
    return Template.fromJson(_named(json));
  }

  /// The interface is owner-scoped for the server's sake; over HTTP the caller
  /// is whoever the auth header says, so [userId] plays no part in the request.
  @override
  Future<Iterable<TemplateFolder>> getFolders({required String userId}) async {
    final (folders, _) = _listIn(await get(Router.templateFolders), 'folders', from: Router.templateFolders);
    // whole or not at all: the caller replaces its folders with these, so a
    // folder skipped here would delete its local copy (see [_readable])
    return _readable(folders, TemplateFolder.fromJson);
  }

  @override
  Future<TemplateFolder> createFolder({required String userId, required TemplateFolder folder}) async {
    return (await replayFolder(folder)).row;
  }

  /// See [replayWorkout]. A `200` here can also be a name match, like
  /// [replayExercise]: the account's folder by that name comes back, under
  /// its own id. A folder made in the app carries no id until the server
  /// mints one, so the key is sent only when there is one to send.
  Future<({TemplateFolder row, bool created})> replayFolder(TemplateFolder folder) async {
    final (json, created) = _created(
      await post(
        Router.templateFolders,
        body: {'id': ?folder.id, 'name': folder.name, 'order': folder.order},
      ),
    );
    return (row: TemplateFolder.fromJson(json), created: created);
  }

  @override
  Future<TemplateFolder> updateFolder({
    required String userId,
    required String folderId,
    required TemplateFolder folder,
  }) async {
    final (json, _) = await put(
      Router.templateFolder(folderId),
      body: {'name': folder.name, 'order': folder.order},
    );
    return TemplateFolder.fromJson(json);
  }

  @override
  Future<void> deleteFolder({required String userId, required String folderId}) {
    return delete(Router.templateFolder(folderId));
  }

  @override
  Future<Iterable<TemplateShare>> shareFolder({
    required String coachId,
    required String targetUserId,
    required String folderId,
  }) async {
    final path = Router.folderShare(targetUserId, folderId);
    final (shares, _) = _listIn(await post(path), 'shares', from: path);
    return _readable(shares, _shareFromJson);
  }

  /// [TemplateShare] only knows how to read itself off a database row; this is
  /// its wire shape, which nests the student as `assignedTo`.
  static TemplateShare _shareFromJson(Map json) {
    return TemplateShare(
      id: json['id'].toString(),
      masterTemplateId: json['masterTemplateId'].toString(),
      studentTemplateId: json['studentTemplateId'].toString(),
      templateName: json['templateName'] as String? ?? '',
      assignedTo: switch (json['assignedTo']) {
        final Map m => Profile.fromJson(m),
        _ => throw ArgumentError.value(json, 'assignedTo', 'a share needs its student'),
      },
      assignedAt: switch (json['assignedAt']) {
        final String s => DateTime.parse(s),
        _ => DateTime.timestamp(),
      },
    );
  }
}
