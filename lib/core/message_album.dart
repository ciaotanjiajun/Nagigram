import 'models.dart';

/// 会话里的一条显示项：普通消息只有一条，相册包含同组的多条消息。
class MessageDisplayItem {
  MessageDisplayItem({required this.messages});

  final List<TgMessage> messages;

  bool get isAlbum => messages.length > 1;

  int get id => messages.first.id;

  bool containsId(int messageId) =>
      messages.any((message) => message.id == messageId);

  int get albumId => messages.first.mediaAlbumId;
}

/// 把连续的、共享同一非 0 media_album_id 的图片 / 视频消息合并为一个相册显示项。
/// 其余消息原样保留为单项；点赞、系统消息等不同相册 id 的消息不会被误合并。
List<MessageDisplayItem> groupMessagesByAlbum(List<TgMessage> messages) {
  final items = <MessageDisplayItem>[];
  for (final message in messages) {
    final canJoinAlbum =
        message.mediaAlbumId > 0 && (message.isPhoto || message.isVideo);
    if (canJoinAlbum && items.isNotEmpty) {
      final last = items.last;
      final lastMessage = last.messages.last;
      final lastCanAlbum =
          lastMessage.mediaAlbumId > 0 &&
          (lastMessage.isPhoto || lastMessage.isVideo);
      if (lastCanAlbum && lastMessage.mediaAlbumId == message.mediaAlbumId) {
        last.messages.add(message);
        continue;
      }
    }
    items.add(MessageDisplayItem(messages: [message]));
  }
  return items;
}
