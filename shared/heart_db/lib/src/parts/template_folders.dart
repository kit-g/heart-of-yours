part of '../../heart_db.dart';

/// What a folder made, renamed or deleted on this device still owes the
/// account (heart-of-yours#917).
enum OwedFolderChange {
  /// The server has never had it.
  created,

  /// Its name or its place changed.
  edited,

  /// It is gone here: out of every read, kept until the server is told.
  deleted,
}

/// `template_folders.owed`, and `templates.filing_owed`'s one value.
const _owedFolderCodes = {OwedFolderChange.created: 1, OwedFolderChange.edited: 2, OwedFolderChange.deleted: 3};

/// The local mirror of the user's template folders.
///
/// A folder is made, renamed and deleted here first (heart-of-yours#917),
/// under an id the device mints, and marked owed until the server has it:
/// [oweTemplateFolder], [settleTemplateFolder]. [storeTemplateFolders]
/// replaces what the server confirmed, and leaves what is owed alone.
mixin _TemplateFolders on _LocalDatabase {
  Future<Iterable<TemplateFolder>> getTemplateFolders(String userId) async {
    final rows = await _db.rawQuery(sql.getTemplateFolders, [userId]);
    return _readable(rows, TemplateFolder.fromRow, what: 'template folder');
  }

  /// Replaces the folders the server confirmed with [folders]. A folder still
  /// owed stays as the device has it: the server's copy is older.
  Future<void> storeTemplateFolders(Iterable<TemplateFolder> folders, {required String userId}) {
    return _db.transaction(
      (txn) async {
        await txn.delete(_templateFolders, where: 'user_id = ? AND owed = 0', whereArgs: [userId]);

        final batch = txn.batch();
        for (final folder in folders) {
          batch.insert(_templateFolders, folder.toDbRow(userId), conflictAlgorithm: .ignore);
        }
        await batch.commit(noResult: true);

        // A folder deleted on another device leaves its templates pointing at a
        // row that no longer exists; the server would have come back with them
        // unfiled, so the mirror follows.
        await txn.rawUpdate(
          'UPDATE $_templates SET folder_id = NULL '
          'WHERE user_id = ? AND folder_id IS NOT NULL '
          'AND folder_id NOT IN (SELECT id FROM $_templateFolders)',
          [userId],
        );
      },
    );
  }

  /// Upserts one server-confirmed folder: nothing about it is owed.
  Future<void> storeTemplateFolder(TemplateFolder folder, {required String userId}) {
    return _db.insert(_templateFolders, folder.toDbRow(userId), conflictAlgorithm: .replace);
  }

  /// [folder] as this device has it, owed to the server as [owed]. A
  /// deletion unfiles the templates inside, as the server will.
  Future<void> oweTemplateFolder(TemplateFolder folder, {required String userId, required OwedFolderChange owed}) {
    return _db.transaction((txn) async {
      await txn.insert(
        _templateFolders,
        {...folder.toDbRow(userId), 'owed': _owedFolderCodes[owed]},
        conflictAlgorithm: .replace,
      );
      if (owed == .deleted) {
        await txn.update(_templates, {'folder_id': null}, where: 'folder_id = ?', whereArgs: [folder.id]);
      }
    });
  }

  /// [userId]'s folders still owed to the server, the deleted ones among them.
  Future<List<(TemplateFolder, OwedFolderChange)>> getOwedTemplateFolders(String userId) async {
    final rows = await _db.query(_templateFolders, where: 'user_id = ? AND owed > 0', whereArgs: [userId]);
    final byCode = {for (final MapEntry(:key, :value) in _owedFolderCodes.entries) value: key};
    return [
      for (final row in rows)
        if (byCode[row['owed']] case final OwedFolderChange owed) (TemplateFolder.fromRow(row), owed),
    ];
  }

  /// The server has [folderId] as the device does: owed nothing. A deletion's
  /// row goes with it.
  Future<void> settleTemplateFolder(String folderId, {required String userId}) {
    return _db.transaction((txn) async {
      await txn.delete(
        _templateFolders,
        where: 'id = ? AND user_id = ? AND owed = ?',
        whereArgs: [folderId, userId, _owedFolderCodes[OwedFolderChange.deleted]],
      );
      await txn.update(_templateFolders, {'owed': 0}, where: 'id = ? AND user_id = ?', whereArgs: [folderId, userId]);
    });
  }

  /// [mine], made here, is [theirs] on the server: the account had a folder
  /// by its name. The templates filed in [mine] are filed in [theirs], still
  /// owed, and [mine] is gone.
  Future<void> adoptTemplateFolder(String mine, TemplateFolder theirs, {required String userId}) {
    return _db.transaction((txn) async {
      await txn.insert(_templateFolders, theirs.toDbRow(userId), conflictAlgorithm: .ignore);
      await txn.update(
        _templates,
        {'folder_id': theirs.id, 'filing_owed': 1},
        where: 'folder_id = ? AND user_id = ?',
        whereArgs: [mine, userId],
      );
      await txn.delete(_templateFolders, where: 'id = ? AND user_id = ?', whereArgs: [mine, userId]);
    });
  }

  /// [templateId] filed in [folderId], or out of any, here: owed to the
  /// server until [settleTemplateFiling].
  Future<void> oweTemplateFiling(String templateId, {String? folderId}) {
    return _db.update(
      _templates,
      {'folder_id': folderId, 'filing_owed': 1},
      where: 'id = ?',
      whereArgs: [templateId],
    );
  }

  /// [userId]'s templates whose filing is owed, each with the folder it is in.
  Future<Map<String, String?>> getOwedTemplateFilings(String userId) async {
    final rows = await _db.query(
      _templates,
      columns: ['id', 'folder_id'],
      where: 'user_id = ? AND filing_owed = 1',
      whereArgs: [userId],
    );
    return {for (final row in rows) row['id'] as String: row['folder_id'] as String?};
  }

  /// The server has [templateId] filed where the device does.
  Future<void> settleTemplateFiling(String templateId) {
    return _db.update(_templates, {'filing_owed': 0}, where: 'id = ?', whereArgs: [templateId]);
  }

  /// Unfiles — never deletes — the templates inside, matching the server's
  /// `ON DELETE SET NULL`.
  Future<void> deleteTemplateFolder(String folderId, {required String userId}) {
    return _db.transaction(
      (txn) async {
        await txn.update(
          _templates,
          {'folder_id': null},
          where: 'folder_id = ?',
          whereArgs: [folderId],
        );
        await txn.delete(
          _templateFolders,
          where: 'id = ? AND user_id = ?',
          whereArgs: [folderId, userId],
        );
      },
    );
  }

  Future<void> fileTemplate(String templateId, {String? folderId}) {
    return _db.update(
      _templates,
      {'folder_id': folderId},
      where: 'id = ?',
      whereArgs: [templateId],
    );
  }
}

extension on TemplateFolder {
  Map<String, dynamic> toDbRow(String userId) {
    return {
      'id': id,
      'user_id': userId,
      'name': name,
      'order_index': order,
      'created_at': createdAt?.toUtc().toIso8601String(),
    };
  }
}
