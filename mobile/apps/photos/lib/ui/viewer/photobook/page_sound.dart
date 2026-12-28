import "dart:async";
import "dart:io";

import "package:audio_session/audio_session.dart";
import "package:just_audio/just_audio.dart";
import "package:logging/logging.dart";
import "package:photos/settings/local_settings.dart";

class PageSound {
  factory PageSound(LocalSettings settings) {
    unawaited(AudioSession.instance);
    return PageSound.withPlayer(
      settings,
      AudioPlayer(
        handleAudioSessionActivation: false,
        handleInterruptions: false,
        androidApplyAudioAttributes: false,
        audioLoadConfiguration: const AudioLoadConfiguration(
          darwinLoadControl: DarwinLoadControl(
            automaticallyWaitsToMinimizeStalling: false,
          ),
        ),
      ),
      android: Platform.isAndroid ? AndroidAudioManager() : null,
      ios: Platform.isIOS ? AVAudioSession() : null,
    );
  }

  PageSound.withPlayer(
    this._settings,
    this._player, {
    AndroidAudioManager? android,
    AVAudioSession? ios,
  }) : _android = android,
       _ios = ios {
    loaded = _load();
  }

  final LocalSettings _settings;
  final AudioPlayer _player;
  final AndroidAudioManager? _android;
  final AVAudioSession? _ios;
  final _log = Logger("PageSound");
  late final Future<void> loaded;
  Future<void> Function(bool played)? _restore;
  bool _ready = false;
  bool _closed = false;

  Future<void> _load() async {
    try {
      if (_android != null) {
        await _player.setAndroidAudioAttributes(
          const AndroidAudioAttributes(
            usage: AndroidAudioUsage.assistanceSonification,
            contentType: AndroidAudioContentType.sonification,
          ),
        );
      }
      if (_ios case final ios?) {
        final category = await ios.category;
        if (category != AVAudioSessionCategory.ambient) {
          final options = await ios.categoryOptions;
          final mode = await ios.mode;
          final policy = await ios.routeSharingPolicy;
          if (_closed) return;
          await ios.setCategory(AVAudioSessionCategory.ambient);
          _restore = (played) async {
            if (await ios.category != AVAudioSessionCategory.ambient) return;
            if (played) await ios.setActive(false);
            await ios.setCategory(category, options, mode, policy);
          };
        }
      }
      if (_closed) return;
      await _player.setAsset("assets/page_turn.wav");
      _ready = true;
    } catch (error, stack) {
      _log.warning("Could not load the page sound", error, stack);
    }
  }

  Future<void> play() async {
    if (!_ready || _closed || !_settings.photobookPageSound) return;
    try {
      if (_android != null &&
          await _android.getRingerMode() != AndroidRingerMode.normal) {
        return;
      }
      if (_ios != null &&
          await _ios.category != AVAudioSessionCategory.ambient) {
        return;
      }
      if (_closed || !_settings.photobookPageSound) return;
      if (_player.playing) {
        await _player.seek(Duration.zero);
      } else {
        await _player.play();
      }
    } catch (error, stack) {
      _log.warning("Could not play the page sound", error, stack);
    }
  }

  Future<void> dispose() async {
    _closed = true;
    await loaded;
    try {
      final played = _player.playing;
      await _player.dispose().whenComplete(() => _restore?.call(played));
    } catch (error, stack) {
      _log.warning("Could not release the page sound", error, stack);
    }
  }
}
