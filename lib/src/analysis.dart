/// Thin wrapper over the analyzer with an in-memory overlay so mutated
/// sources can be type-checked without touching disk.
library;

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';

class Analyzer {
  Analyzer(String root, String sdkPath)
    : overlay = OverlayResourceProvider(PhysicalResourceProvider.INSTANCE) {
    collection = AnalysisContextCollection(
      includedPaths: [root],
      resourceProvider: overlay,
      sdkPath: sdkPath,
    );
  }

  final OverlayResourceProvider overlay;
  late final AnalysisContextCollection collection;
  int _stamp = 1;
  final Set<String> _overlaid = {};

  Future<ResolvedUnitResult> resolve(String path) async {
    final ctx = collection.contextFor(path);
    final r = await ctx.currentSession.getResolvedUnit(path);
    if (r is ResolvedUnitResult) return r;
    throw StateError('Cannot resolve $path: $r');
  }

  /// Sets (content != null) or clears (content == null) overlays.
  Future<void> setOverlays(Map<String, String?> contents) async {
    final touched = <String>{};
    contents.forEach((path, content) {
      if (content == null) {
        if (_overlaid.remove(path)) {
          overlay.removeOverlay(path);
          touched.add(path);
        }
      } else {
        overlay.setOverlay(path, content: content, modificationStamp: _stamp++);
        _overlaid.add(path);
        touched.add(path);
      }
    });
    for (final path in touched) {
      collection.contextFor(path).changeFile(path);
    }
    for (final ctx in collection.contexts) {
      await ctx.applyPendingFileChanges();
    }
  }

  Future<void> clearOverlays() =>
      setOverlays({for (final p in _overlaid.toList()) p: null});

  Future<List<Diagnostic>> errors(String path) async {
    final r = await resolve(path);
    return r.diagnostics.where((d) => d.severity == Severity.error).toList();
  }

  Future<void> dispose() => collection.dispose();
}
