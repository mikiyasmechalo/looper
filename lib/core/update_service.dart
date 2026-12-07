import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:looper_player/core/providers.dart';
import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class UpdateService {
  static const repoUrl = 'https://api.github.com/repos/mikiyasmechalo/looper/releases/latest';
  static const releasesListUrl = 'https://api.github.com/repos/mikiyasmechalo/looper/releases';
  static const releasesHtmlUrl = 'https://github.com/mikiyasmechalo/looper/releases';

  static Future<void> checkForUpdates({
    WidgetRef? ref,
    BuildContext? context,
    bool manual = false,
  }) async {
    try {
      if (ref != null) {
        final settings = ref.read(settingsProvider);
        if (!manual && !settings.enableUpdateNotifications) {
          return;
        }
      }

      final PackageInfo packageInfo = await PackageInfo.fromPlatform();
      final currentVersion = packageInfo.version;

      final headers = {
        'User-Agent': 'Looper-Player',
        'Accept': 'application/vnd.github.v3+json',
      };

      http.Response response = await http
          .get(Uri.parse(repoUrl), headers: headers)
          .timeout(
            const Duration(seconds: 8),
            onTimeout: () => http.Response('', 408),
          );

      // If /releases/latest returns 404 (common when releases are tagged as pre-release / beta),
      // query the releases list directly.
      if (response.statusCode != 200) {
        response = await http
            .get(Uri.parse(releasesListUrl), headers: headers)
            .timeout(
              const Duration(seconds: 8),
              onTimeout: () => http.Response('', 408),
            );
      }

      if (response.statusCode == 200) {
        final dynamic rawData = json.decode(response.body);
        final Map<String, dynamic> data;
        if (rawData is List) {
          final nonDraft = rawData
              .whereType<Map<String, dynamic>>()
              .where((r) => r['draft'] != true)
              .toList();
          data = nonDraft.isNotEmpty ? nonDraft.first : <String, dynamic>{};
        } else {
          data = rawData is Map<String, dynamic>
              ? rawData
              : <String, dynamic>{};
        }
        final String tagName = data['tag_name'] ?? '';
        final String htmlUrl = data['html_url'] ?? releasesHtmlUrl;

        if (ref != null && !manual) {
          final settings = ref.read(settingsProvider);
          if (settings.skippedUpdateVersion.isNotEmpty &&
              settings.skippedUpdateVersion == tagName) {
            return;
          }
          final miniMode = ref.read(miniPlayerModeProvider);
          if (miniMode != MiniPlayerMode.none) {
            return;
          }
        }

        if (tagName.isNotEmpty && isUpdateAvailable(currentVersion, tagName)) {
          if (context != null && context.mounted) {
            _showUpdateDialog(context, ref, tagName, htmlUrl);
          } else {
            _showUpdateSnackbar(ref, tagName, htmlUrl);
          }
        } else if (manual) {
          final messenger = scaffoldMessengerKey.currentState;
          messenger?.clearSnackBars();
          messenger?.showSnackBar(
            SnackBar(
              backgroundColor: const Color(0xFF1E1E1C),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              content: Row(
                children: [
                  const Icon(LucideIcons.checkCircle2, color: Color(0xFF41C25E), size: 20),
                  const SizedBox(width: 12),
                  Text(
                    "You're on the latest version (v$currentVersion)",
                    style: AppFonts.jostStyle(color: Colors.white, fontSize: 13),
                  ),
                ],
              ),
            ),
          );
        }
      } else if (manual) {
        final messenger = scaffoldMessengerKey.currentState;
        messenger?.clearSnackBars();
        messenger?.showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFF1E1E1C),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            content: Text(
              'No new updates found.',
              style: AppFonts.jostStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
        );
      }
    } catch (_) {
      if (manual) {
        final messenger = scaffoldMessengerKey.currentState;
        messenger?.clearSnackBars();
        messenger?.showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFF1E1E1C),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            content: Text(
              'Could not check for updates. Please check your network.',
              style: AppFonts.jostStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
        );
      }
    }
  }

  static bool isUpdateAvailable(String current, String latest) {
    final cur = _parseSemVer(current);
    final lat = _parseSemVer(latest);
    if (cur == null || lat == null) return false;

    final maxCore = cur.core.length > lat.core.length
        ? cur.core.length
        : lat.core.length;
    for (int i = 0; i < maxCore; i++) {
      final c = i < cur.core.length ? cur.core[i] : 0;
      final l = i < lat.core.length ? lat.core[i] : 0;
      if (l > c) return true;
      if (l < c) return false;
    }

    // Equal core versions: stable release (empty preRelease) > pre-release.
    if (cur.preRelease.isEmpty && lat.preRelease.isEmpty) return false;
    if (cur.preRelease.isNotEmpty && lat.preRelease.isEmpty) return true;
    if (cur.preRelease.isEmpty && lat.preRelease.isNotEmpty) return false;

    final minPre = cur.preRelease.length < lat.preRelease.length
        ? cur.preRelease.length
        : lat.preRelease.length;
    for (int i = 0; i < minPre; i++) {
      final a = cur.preRelease[i];
      final b = lat.preRelease[i];
      final aInt = int.tryParse(a);
      final bInt = int.tryParse(b);
      if (aInt != null && bInt != null) {
        if (bInt != aInt) return bInt > aInt;
      } else if (aInt != null || bInt != null) {
        // SemVer 2.0.0: numeric identifiers have lower precedence than non-numeric.
        return aInt != null;
      } else {
        final cmp = b.toLowerCase().compareTo(a.toLowerCase());
        if (cmp != 0) return cmp > 0;
      }
    }
    return lat.preRelease.length > cur.preRelease.length;
  }

  static ({List<int> core, List<String> preRelease})? _parseSemVer(
    String raw,
  ) {
    final withoutBuild = raw.trim().split('+').first;
    final match = RegExp(
      r'^[^0-9]*(\d+(?:\.\d+)*)(?:-([0-9A-Za-z.-]+))?',
    ).firstMatch(withoutBuild);
    if (match == null) return null;

    final coreStr = match.group(1)!;
    final preStr = match.group(2);
    final core = coreStr.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final preRelease = (preStr == null || preStr.isEmpty)
        ? const <String>[]
        : preStr.split('.').where((s) => s.isNotEmpty).toList();
    return (core: core, preRelease: preRelease);
  }

  static void _showUpdateDialog(
    BuildContext context,
    WidgetRef? ref,
    String newVersion,
    String htmlUrl,
  ) {
    if (ref != null && ref.read(miniPlayerModeProvider) != MiniPlayerMode.none) {
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFF41C25E).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(LucideIcons.sparkles, color: Color(0xFF41C25E), size: 20),
            ),
            const SizedBox(width: 12),
            Text(
              'Update Available!',
              style: AppFonts.jostStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'A new release ($newVersion) is available on GitHub with improvements and fixes.',
              style: AppFonts.jostStyle(color: Colors.white70, fontSize: 14, height: 1.4),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (ref != null) {
                ref.read(settingsProvider.notifier).updateSkippedUpdateVersion(newVersion);
              }
              Navigator.pop(ctx);
            },
            child: Text(
              'Skip This Version',
              style: AppFonts.jostStyle(color: Colors.white38, fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Later',
              style: AppFonts.jostStyle(color: Colors.white54, fontSize: 13),
            ),
          ),
          FilledButton.icon(
            onPressed: () async {
              Navigator.pop(ctx);
              final Uri uri = Uri.parse(htmlUrl);
              try {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              } catch (_) {}
            },
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF41C25E),
              foregroundColor: Colors.black,
            ),
            icon: const Icon(LucideIcons.download, size: 16),
            label: Text(
              'Visit Releases',
              style: AppFonts.jostStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  static void _showUpdateSnackbar(WidgetRef? ref, String newVersion, String htmlUrl) {
    if (ref != null && ref.read(miniPlayerModeProvider) != MiniPlayerMode.none) {
      return;
    }
    final state = scaffoldMessengerKey.currentState;
    if (state == null) return;

    state.clearSnackBars();
    state.showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF1E1E1C),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        duration: const Duration(seconds: 12),
        content: Row(
          children: [
            const Icon(LucideIcons.downloadCloud, color: Color(0xFF41C25E), size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Update Available ($newVersion)',
                    style: AppFonts.jostStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'New release available on GitHub.',
                    style: AppFonts.jostStyle(
                      color: Colors.white70,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        action: SnackBarAction(
          label: 'VISIT',
          textColor: const Color(0xFF41C25E),
          onPressed: () async {
            final Uri uri = Uri.parse(htmlUrl);
            try {
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            } catch (_) {}
          },
        ),
      ),
    );
  }
}
