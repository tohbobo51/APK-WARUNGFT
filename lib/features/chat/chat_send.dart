import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_store.dart';

/// Shared mime resolution for attachments (photos, documents, audio).
String mimeForName(String name) {
  switch (name.toLowerCase().split('.').last) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'webp':
      return 'image/webp';
    case 'gif':
      return 'image/gif';
    case 'heic':
      return 'image/heic';
    case 'pdf':
      return 'application/pdf';
    case 'txt':
      return 'text/plain';
    case 'zip':
      return 'application/zip';
    case 'm4a':
      return 'audio/mp4';
    case 'aac':
      return 'audio/aac';
    case 'mp3':
      return 'audio/mpeg';
    case 'wav':
      return 'audio/wav';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'xlsx':
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    case 'pptx':
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    default:
      return 'application/octet-stream';
  }
}

/// Sends (or forwards) a message to a direct conversation. Returns the new
/// server message id, or null when the network call failed.
Future<String?> sendDirectMessage(
  SupabaseClient client, {
  required String conversationId,
  required String myId,
  String? body,
  Uint8List? bytes,
  String? name,
  String? replyTo,
  bool forwarded = false,
}) async {
  String? uploadedPath;
  try {
    String? mime;
    int? size;
    if (bytes != null && name != null) {
      mime = mimeForName(name);
      size = bytes.length;
      uploadedPath = '$conversationId/${DateTime.now().microsecondsSinceEpoch}_$name';
      await client.storage.from('chat-attachments').uploadBinary(uploadedPath, bytes, fileOptions: FileOptions(contentType: mime, upsert: false));
    }
    final inserted = await client.from('direct_messages').insert({
      'conversation_id': conversationId,
      'sender_id': myId,
      'body': (body ?? '').isEmpty ? null : body,
      if (replyTo != null && !replyTo.startsWith('local-')) 'reply_to': replyTo,
      'is_forwarded': forwarded,
      if (uploadedPath != null) ...{
        'attachment_path': uploadedPath,
        'attachment_name': name,
        'attachment_mime': mime,
        'attachment_size': size,
      },
    }).select('id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at,reply_to,edited_at,deleted_at').single();
    final row = Map<String, dynamic>.from(inserted);
    row['conversation_id'] = conversationId;
    row['is_forwarded'] = forwarded ? 1 : 0;
    if (uploadedPath != null) {
      final appDir = await getApplicationSupportDirectory();
      final mediaDir = Directory('${appDir.path}/chat_media');
      await mediaDir.create(recursive: true);
      final localPath = '${mediaDir.path}/sent_${DateTime.now().microsecondsSinceEpoch}_$name';
      await File(localPath).writeAsBytes(bytes!, flush: true);
      row['attachment_local_path'] = localPath;
    }
    await ChatStore.forUser(myId).saveOwnMessage(row);
    return row['id'].toString();
  } catch (_) {
    if (uploadedPath != null) {
      try {
        await client.storage.from('chat-attachments').remove([uploadedPath]);
      } catch (_) {}
    }
    return null;
  }
}

/// Sends (or forwards) a message to a group. Returns the new server message id.
Future<String?> sendGroupMessage(
  SupabaseClient client, {
  required String groupId,
  required String myId,
  String? body,
  Uint8List? bytes,
  String? name,
  String? replyTo,
  bool forwarded = false,
}) async {
  String? uploadedPath;
  try {
    String? mime;
    int? size;
    if (bytes != null && name != null) {
      mime = mimeForName(name);
      size = bytes.length;
      uploadedPath = '$groupId/$myId/${DateTime.now().microsecondsSinceEpoch}_$name';
      await client.storage.from('group-attachments').uploadBinary(uploadedPath, bytes, fileOptions: FileOptions(contentType: mime, upsert: false));
    }
    final messageId = await client.rpc('send_group_message', params: {
      'p_group': groupId,
      'p_body': (body ?? '').isEmpty ? null : body,
      'p_attachment_path': uploadedPath,
      'p_attachment_name': name,
      'p_attachment_mime': mime,
      'p_attachment_size': size,
    });
    if (replyTo != null && !replyTo.startsWith('local-')) {
      try {
        await client.rpc('set_group_message_reply', params: {'p_message': messageId, 'p_reply_to': replyTo});
      } catch (_) {}
    }
    if (forwarded) {
      try {
        await client.rpc('flag_group_message_forwarded', params: {'p_message': messageId});
      } catch (_) {}
    }
    return messageId?.toString();
  } catch (_) {
    if (uploadedPath != null) {
      try {
        await client.storage.from('group-attachments').remove([uploadedPath]);
      } catch (_) {}
    }
    return null;
  }
}
