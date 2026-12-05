import 'package:flutter_test/flutter_test.dart';

import 'package:ar_client/features/chat/live_chat_service.dart';

void main() {
  test('detects YouTube, Twitch, TikTok, and Chat Widget URLs accurately', () {
    expect(
      LiveChatController.detectPlatform('https://www.youtube.com/live/abc123XYZ'),
      LiveChatPlatform.youtube,
    );
    expect(
      LiveChatController.detectPlatform('https://youtu.be/dQw4w9WgXcQ'),
      LiveChatPlatform.youtube,
    );
    expect(
      LiveChatController.detectPlatform('https://www.twitch.tv/shroud'),
      LiveChatPlatform.twitch,
    );
    expect(
      LiveChatController.detectPlatform('https://www.tiktok.com/@gamer_id/live'),
      LiveChatPlatform.tiktok,
    );
    expect(
      LiveChatController.detectPlatform('@gamer_id'),
      LiveChatPlatform.tiktok,
    );
    expect(
      LiveChatController.detectPlatform(
          'https://tikfinity.zerody.one/widget/chat?cid=12345'),
      LiveChatPlatform.webWidget,
    );
    expect(
      LiveChatController.detectPlatform(
          'https://www.youtube.com/live_chat?v=abc123XYZ'),
      LiveChatPlatform.webWidget,
    );
  });

  test('extracts YouTube video ID, Twitch channel, and TikTok handle', () {
    expect(
      LiveChatController.parseYoutubeVideoId('https://www.youtube.com/live/vid_42?si=1'),
      'vid_42',
    );
    expect(
      LiveChatController.parseYoutubeVideoId('https://www.youtube.com/watch?v=hello99'),
      'hello99',
    );
    expect(
      LiveChatController.parseTwitchChannel('https://twitch.tv/MyChannel/'),
      'mychannel',
    );
    expect(
      LiveChatController.parseTikTokHandle('https://www.tiktok.com/@ar_streamer/live'),
      'ar_streamer',
    );
  });

  test('parses Twitch IRCv3 PRIVMSG with tags and badges', () {
    const raw =
        '@badges=moderator/1;display-name=RinaLive;id=msg-77 :rinalive!rinalive@rinalive.tmi.twitch.tv PRIVMSG #ar_channel :Mantap banget streamnya!';
    final parsed = LiveChatController.parseTwitchIrcLine(raw);
    expect(parsed, isNotNull);
    expect(parsed!.author, 'RinaLive');
    expect(parsed.text, 'Mantap banget streamnya!');
    expect(parsed.badge, 'MOD');
    expect(parsed.id, 'msg-77');
  });

  test('parses YouTube get_live_chat JSON messages and continuation token', () {
    final json = <String, dynamic>{
      'continuationContents': <String, dynamic>{
        'liveChatContinuation': <String, dynamic>{
          'continuations': <dynamic>[
            <String, dynamic>{
              'timedContinuationData': <String, dynamic>{
                'continuation': 'NEXT_CONT_TOKEN',
                'timeoutMs': 2500,
              },
            },
          ],
          'actions': <dynamic>[
            <String, dynamic>{
              'addChatItemAction': <String, dynamic>{
                'item': <String, dynamic>{
                  'liveChatTextMessageRenderer': <String, dynamic>{
                    'id': 'yt-1',
                    'authorName': <String, dynamic>{'simpleText': 'Budi'},
                    'message': <String, dynamic>{
                      'runs': <dynamic>[
                        <String, dynamic>{'text': 'Halo bang! '},
                        <String, dynamic>{
                          'emoji': <String, dynamic>{
                            'shortcuts': <String>[':fire:'],
                          },
                        },
                      ],
                    },
                  },
                },
              },
            },
          ],
        },
      },
    };
    final res = LiveChatController.parseYoutubeChatResponse(json);
    expect(res.nextContinuation, 'NEXT_CONT_TOKEN');
    expect(res.delayMs, 2500);
    expect(res.messages.length, 1);
    expect(res.messages.first.author, 'Budi');
    expect(res.messages.first.text, 'Halo bang! :fire:');
  });
}
