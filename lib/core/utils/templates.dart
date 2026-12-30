import 'package:heart_api/heart_api.dart';
import 'package:heart_db/heart_db.dart';
import 'package:heart_models/heart_models.dart';
import 'package:heart_state/heart_state.dart';

/// Presents [LocalDatabase] as the [LocalTemplateFolderService] the [Templates]
/// notifier wants.
///
/// Pure delegation, for the same reason `LocalGoals` exists: `heart_state`
/// depends on interfaces rather than on `heart_db`, and this one cannot live in
/// `heart_models` — that package is the server's, and mirroring folders locally
/// is bookkeeping the server has no notion of. The app is the one place that
/// sees both packages at once, so it does the joining.
class LocalTemplateFolders implements LocalTemplateFolderService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<Iterable<TemplateFolder>> getFolders(String userId) => _db.getTemplateFolders(userId);

  @override
  Future<void> storeFolders(Iterable<TemplateFolder> folders, String userId) {
    return _db.storeTemplateFolders(folders, userId: userId);
  }

  @override
  Future<void> storeFolder(TemplateFolder folder, String userId) {
    return _db.storeTemplateFolder(folder, userId: userId);
  }

  @override
  Future<void> deleteFolder(String folderId, String userId) {
    return _db.deleteTemplateFolder(folderId, userId: userId);
  }

  @override
  Future<void> owe(TemplateFolder folder, String userId, OwedFolder owed) {
    return _db.oweTemplateFolder(folder, userId: userId, owed: _change(owed));
  }

  @override
  Future<List<(TemplateFolder, OwedFolder)>> owed(String userId) async {
    return [
      for (final (folder, change) in await _db.getOwedTemplateFolders(userId))
        (
          folder,
          switch (change) {
            .created => OwedFolder.created,
            .edited => OwedFolder.edited,
            .deleted => OwedFolder.deleted,
          },
        ),
    ];
  }

  @override
  Future<void> settle(String folderId, String userId) => _db.settleTemplateFolder(folderId, userId: userId);

  @override
  Future<void> adopt(String mine, TemplateFolder theirs, String userId) {
    return _db.adoptTemplateFolder(mine, theirs, userId: userId);
  }

  @override
  Future<void> oweFiling(String templateId, String? folderId) => _db.oweTemplateFiling(templateId, folderId: folderId);

  @override
  Future<Map<String, String?>> owedFilings(String userId) => _db.getOwedTemplateFilings(userId);

  @override
  Future<void> settleFiling(String templateId) => _db.settleTemplateFiling(templateId);

  static OwedFolderChange _change(OwedFolder owed) {
    return switch (owed) {
      .created => .created,
      .edited => .edited,
      .deleted => .deleted,
    };
  }
}

/// Presents [LocalDatabase] as the [PendingTemplateService] the [Templates]
/// notifier wants: what a template owes the server sits on its mirror row.
class PendingTemplates implements PendingTemplateService {
  final LocalDatabase _db;

  const new(this._db);

  @override
  Future<Map<String, Template?>> getPending(String userId) => _db.getPendingTemplates(userId);

  @override
  Future<void> markPending(String templateId, Template base) => _db.markTemplatePending(templateId, base);

  @override
  Future<void> clearPending(String templateId) => _db.clearTemplatePending(templateId);
}

/// Presents [Api] as the [RemoteTemplateFilingService] the [Templates] notifier
/// wants — the folder CRUD travels as [ApiTemplateFolderService], which [Api]
/// implements itself, and this carries the one call that interface lacks.
class RemoteTemplateFiling implements RemoteTemplateFilingService {
  final Api _api;

  const new(this._api);

  @override
  Future<Template> moveTemplate(Template template, {required String? folderId}) {
    return _api.moveTemplate(template, folderId: folderId);
  }

  @override
  Future<Template> getTemplate(String templateId) => _api.getTemplate(templateId);

  @override
  Future<Template> editSharedTemplate(Template template, {required int baseRevision, required String changeId}) {
    return _api.editTemplate(template, baseRevision: baseRevision, changeId: changeId);
  }
}
