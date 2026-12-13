import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Original bytes live beside the owning database, including in CLI sandboxes.
class AttachmentStore {
  AttachmentStore.forDatabase(String databasePath)
      : directory = Directory('$databasePath.attachments');

  final Directory directory;

  Future<String> retain(String path, {String? filename}) async {
    final source = File(path);
    if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
      throw const FileSystemException('Attachment is unavailable');
    }
    await directory.create(recursive: true);
    final staging = await directory.createTemp('.import-');
    try {
      final copy = await source.copy(p.join(staging.path, 'file'));
      final digest = await sha256.bind(copy.openRead()).single;
      final ext = p.extension(filename ?? '').toLowerCase();
      final key = '$digest${RegExp(r'^\.[a-z0-9]{1,12}$').hasMatch(ext) ? ext : ''}';
      final destination = file(key);
      if (!await destination.exists()) await copy.rename(destination.path);
      return key;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  File file(String key) {
    if (!RegExp(r'^[a-f0-9]{64}(\.[a-z0-9]{1,12})?$').hasMatch(key)) {
      throw ArgumentError('Invalid attachment storage key');
    }
    return File(p.join(directory.path, key));
  }
}
