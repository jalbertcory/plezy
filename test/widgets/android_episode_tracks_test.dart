import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/services/plex_mappers.dart';
import 'package:plezy/widgets/android_episode_tracks.dart';

class _Client extends Fake implements MediaServerClient {
  final MediaItem detail;
  final requests = <String>[];

  _Client(this.detail);

  @override
  Future<MediaItem?> fetchItem(String id) async {
    requests.add(id);
    return detail;
  }
}

MediaItem _episode({List<Map<String, dynamic>>? streams}) {
  return PlexMappers.mediaItem(
    PlexMetadataDto.fromJsonWithImages({
      'ratingKey': '42',
      'type': 'episode',
      'title': 'Episode',
      'Media': [
        {
          'id': 123,
          'audioCodec': 'eac3',
          'audioChannels': 2,
          'Part': [
            {'id': 456, 'file': '/series/episode.HDR.mkv', 'Stream': ?streams},
          ],
        },
      ],
    }),
  );
}

Future<void> _pump(WidgetTester tester, MediaItem episode, _Client client, {bool offline = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AndroidEpisodeTracks(episode: episode, client: client, isOffline: offline),
      ),
    ),
  );
}

void main() {
  const audio = {'id': 1, 'streamType': 2, 'languageCode': 'jpn'};
  const subtitle = {'id': 2, 'streamType': 3, 'languageCode': 'eng'};

  testWidgets('Plex season quality hints trigger a lookup for actual episode tracks', (tester) async {
    final client = _Client(_episode(streams: [audio, subtitle]));
    await _pump(tester, _episode(), client);
    expect(find.text('Loading audio and subtitles…'), findsOneWidget);
    await tester.pump();
    expect(client.requests, ['42']);
    expect(find.text('Audio: Japanese'), findsOneWidget);
    expect(find.text('English subtitles: Yes'), findsOneWidget);
  });

  testWidgets('Plex forced flag alone does not imply signs and songs', (tester) async {
    final client = _Client(
      _episode(
        streams: [
          audio,
          {...subtitle, 'title': 'American English', 'forced': 1},
        ],
      ),
    );
    await _pump(tester, _episode(), client);
    await tester.pump();
    expect(find.text('English subtitles: Forced'), findsOneWidget);
  });

  testWidgets('quality hints alone are unavailable even after the detail lookup', (tester) async {
    final client = _Client(_episode());
    await _pump(tester, _episode(), client);
    await tester.pump();
    expect(client.requests, ['42']);
    expect(find.text('Audio/subtitle info unavailable'), findsOneWidget);
  });

  testWidgets('offline quality hints do not imply a lack of English subtitles', (tester) async {
    final client = _Client(_episode());
    await _pump(tester, _episode(), client, offline: true);
    expect(client.requests, isEmpty);
    expect(find.text('Audio/subtitle info unavailable'), findsOneWidget);
  });

  testWidgets('actual audio without subtitles needs no lookup even with an HDR hint', (tester) async {
    final client = _Client(_episode());
    await _pump(tester, _episode(streams: [audio]), client);
    expect(client.requests, isEmpty);
    expect(find.text('Audio: Japanese'), findsOneWidget);
    expect(find.text('English subtitles: None listed'), findsOneWidget);
  });
}
