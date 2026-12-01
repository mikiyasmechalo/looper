import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'audio_service.dart';
import 'db_service.dart';
import 'package:isar/isar.dart';
import 'window_state_service.dart';

final scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
final rootNavigatorKey = GlobalKey<NavigatorState>();

final audioServiceProvider = Provider<AudioService>((ref) {
  final service = AudioService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final isarProvider = Provider<Isar>((ref) {
  return DbService.isar;
});

final startupFileProvider = Provider<String?>((ref) => null);
final startupArgsProvider = Provider<List<String>>((ref) => const []);

final searchFocusNodeProvider = Provider<FocusNode>((ref) {
  final node = FocusNode(debugLabel: 'SearchFocusNode');
  ref.onDispose(() => node.dispose());
  return node;
});

final overlayModeProvider = StateProvider<bool>((ref) => false);

final forceWelcomeProvider = StateProvider<bool>((ref) => false);

final showTopSearchProvider = StateProvider<bool>((ref) => false);

enum ExpandedPlayerPanelTab { queue, lyrics }

final expandedPlayerPanelProvider =
    StateProvider<ExpandedPlayerPanelTab?>((ref) => null);

enum MiniPlayerToggleAction { lyrics, queue }

final miniPlayerPanelCommandProvider =
    StateProvider<({MiniPlayerToggleAction action, int seq})?>((ref) => null);

/// Which desktop mini-player mode is currently active.
enum MiniPlayerMode { none, miniPlayer, cornerWidget }

class MiniPlayerModeNotifier extends StateNotifier<MiniPlayerMode> {
  MiniPlayerModeNotifier([super.initialMode = MiniPlayerMode.none]);

  void setMode(MiniPlayerMode mode) => state = mode;
  @override
  set state(MiniPlayerMode value) => super.state = value;
}

final miniPlayerModeProvider =
    StateNotifierProvider<MiniPlayerModeNotifier, MiniPlayerMode>((ref) {
  final initialWindow = ref.watch(initialWindowStateProvider);
  if (initialWindow.playerType == 'miniPlayer') {
    return MiniPlayerModeNotifier(MiniPlayerMode.miniPlayer);
  }
  if (initialWindow.playerType == 'cornerWidget') {
    return MiniPlayerModeNotifier(MiniPlayerMode.cornerWidget);
  }
  return MiniPlayerModeNotifier(MiniPlayerMode.none);
});
