import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/feedback/app_modals.dart';
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../widgets/common.dart';
import '../../widgets/glass.dart';
import '../../widgets/undo_snack_bar.dart';
import 'lesson_names.dart';
import 'recycle_bin.dart';

/// «Eliminati di recente»: registrazioni e appunti eliminati negli ultimi
/// 30 giorni, da ripristinare (con «Annulla» nell'avviso, che li rimette
/// qui) o cancellare per sempre. «Svuota» è un pulsante grande sopra
/// l'elemento eliminato per ultimo.
class RecentlyDeletedScreen extends StatefulWidget {
  const RecentlyDeletedScreen({super.key});

  @override
  State<RecentlyDeletedScreen> createState() => _RecentlyDeletedScreenState();
}

class _RecentlyDeletedScreenState extends State<RecentlyDeletedScreen> {
  late final AppServices _s = context.read<AppServices>();
  late Future<List<TrashEntry>> _items = _load();

  /// Nomi mostrati, per id dell'elemento ([trashTitle]).
  Map<String, LessonTitle> _titles = const {};

  Future<List<TrashEntry>> _load() async {
    final items = await _s.trash.list();
    final bin = await _s.trash.dir();
    final titles = <String, LessonTitle>{};
    for (final e in items) {
      titles[e.id] = await trashTitle(e, Directory(p.join(bin.path, e.id)));
    }
    _titles = titles;
    return items;
  }

  /// Nome di [e] su una riga (avvisi e conferme).
  String _line(TrashEntry e) => (_titles[e.id] ?? LessonTitle(e.title)).line;

  /// Dopo un'operazione (anche a schermata già chiusa: niente setState).
  void _reload() {
    if (!mounted) return;
    setState(() {
      _items = _load();
    });
  }

  /// Elementi in lavorazione (doppio tocco su «Ripristina»).
  final Set<String> _busy = {};

  Future<void> _restore(TrashEntry e) async {
    if (!_busy.add(e.id)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final files = await _s.trash.restore(e);
      _s.revision.bump();
      if (messenger != null && messenger.mounted) {
        if (files.isEmpty) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  tr('Niente da ripristinare.', 'Nothing to restore.'),
                ),
              ),
            );
        } else {
          showUndoSnackBar(
            context,
            tr('«${_line(e)}» ripristinato.', '«${_line(e)}» restored.'),
            messenger: messenger,
            undoneMessage: tr(
              '«${_line(e)}» di nuovo in «Eliminati di recente».',
              '«${_line(e)}» is back in «Recently deleted».',
            ),
            onUndo: () => _undoRestore(e, files),
          );
        }
      }
    } catch (err) {
      if (mounted) {
        showSnack(
          context,
          tr('Ripristino non riuscito: $err', 'Restore failed: $err'),
        );
      }
    } finally {
      _busy.remove(e.id);
    }
    _reload();
  }

  /// «Annulla» dell'avviso: l'elemento torna in «Eliminati di recente».
  Future<void> _undoRestore(TrashEntry e, List<File> files) async {
    try {
      await _s.trash.undoRestore(e, files);
    } catch (err) {
      if (mounted) showSnack(context, tr('Non riuscito: $err', 'Failed: $err'));
    }
    _s.revision.bump();
    if (mounted) _reload();
  }

  Future<void> _delete(TrashEntry e) async {
    if (!await _confirm(
      tr(
        'Eliminare per sempre «${_line(e)}»?',
        'Delete «${_line(e)}» forever?',
      ),
      tr(
        'Il file viene cancellato subito e non si potrà recuperare.',
        'The file is deleted right away and cannot be recovered.',
      ),
    )) {
      return;
    }
    try {
      await _s.trash.deleteForever(e);
    } catch (err) {
      if (mounted) {
        showSnack(
          context,
          tr('Eliminazione non riuscita: $err', 'Delete failed: $err'),
        );
      }
    }
    _reload();
  }

  Future<void> _empty(List<TrashEntry> all) async {
    if (!await _confirm(
      tr('Svuotare «Eliminati di recente»?', 'Empty «Recently deleted»?'),
      tr(
        'Tutti i file vengono cancellati subito e non si potranno recuperare.',
        'All files are deleted right away and cannot be recovered.',
      ),
    )) {
      return;
    }
    var failed = 0;
    for (final e in all) {
      try {
        await _s.trash.deleteForever(e);
      } catch (_) {
        failed++;
      }
    }
    if (failed > 0 && mounted) {
      showSnack(
        context,
        tr(
          'Alcuni file non si sono potuti cancellare.',
          'Some files could not be deleted.',
        ),
      );
    }
    _reload();
  }

  Future<bool> _confirm(String title, String body) async {
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (c) {
        final scheme = Theme.of(c).colorScheme;
        return AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('Annulla', 'Cancel')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr('Elimina', 'Delete')),
            ),
          ],
        );
      },
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<TrashEntry>>(
      future: _items,
      builder: (context, snap) {
        final items = snap.data ?? const <TrashEntry>[];
        return Scaffold(
          appBar: AppBar(
            title: Text(tr('Eliminati di recente', 'Recently deleted')),
          ),
          body: snap.connectionState != ConnectionState.done
              ? const Center(child: CircularProgressIndicator())
              : (snap.hasError
                    // cestino illeggibile: si dice, non «nessun file»
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            tr(
                              'Impossibile leggere «Eliminati di recente»: '
                                  '${snap.error}',
                              'Could not read «Recently deleted»: '
                                  '${snap.error}',
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : _list(context, items)),
        );
      },
    );
  }

  Widget _list(BuildContext context, List<TrashEntry> items) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final date = DateFormat('d MMM', AppLang.intlLocale);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Text(
            tr(
              'Le registrazioni e gli appunti eliminati restano qui 30 giorni, '
                  'poi vengono cancellati.',
              'Deleted recordings and notes stay here for 30 days, '
                  'then they are removed.',
            ),
            style: theme.textTheme.bodySmall,
          ),
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: EmptyState(
              icon: Icons.delete_outline,
              message: tr(
                'Nessun file eliminato di recente.',
                'No recently deleted files.',
              ),
            ),
          )
        else ...[
          // «Svuota» grande, sopra l'elemento eliminato per ultimo: colori
          // di errore del tema (fondo errorContainer, testo
          // onErrorContainer: contrasto AA in tema chiaro e scuro; prima il
          // testo rosso sul fondo tonale azzurro non si leggeva)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: FilledButton.icon(
              key: const Key('trash-empty'),
              style: emptyTrashButtonStyle(theme),
              onPressed: () => _empty(items),
              icon: const Icon(Icons.delete_sweep_outlined),
              label: Text(
                items.length == 1
                    ? tr('Svuota', 'Empty')
                    : tr('Svuota (${items.length})', 'Empty (${items.length})'),
              ),
            ),
          ),
          GlassCard(
            child: Column(
              children: [
                for (final e in items)
                  ListTile(
                    leading: Icon(
                      e.isAudio ? Icons.graphic_eq : Icons.article_outlined,
                      color: theme.colorScheme.primary,
                    ),
                    title: Text((_titles[e.id] ?? LessonTitle(e.title)).title),
                    subtitle: Text(
                      [
                        // il nome scelto dall'utente, sotto data e ora
                        ?_titles[e.id]?.own,
                        [
                          ?e.course,
                          tr(
                            'eliminato il ${date.format(e.deletedAt)}',
                            'deleted on ${date.format(e.deletedAt)}',
                          ),
                          _left(RecycleBin.daysLeft(e.deletedAt, now)),
                        ].join(' · '),
                      ].join('\n'),
                    ),
                    trailing: PopupMenuButton<String>(
                      tooltip: tr('Azioni', 'Actions'),
                      onSelected: (v) =>
                          v == 'ripristina' ? _restore(e) : _delete(e),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'ripristina',
                          child: Text(tr('Ripristina', 'Restore')),
                        ),
                        PopupMenuItem(
                          value: 'elimina',
                          child: Text(
                            tr('Elimina per sempre', 'Delete forever'),
                          ),
                        ),
                      ],
                    ),
                    onTap: () => _restore(e),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  static String _left(int days) => switch (days) {
    0 => tr('cancellato oggi', 'deleted today'),
    1 => tr('resta 1 giorno', '1 day left'),
    _ => tr('restano $days giorni', '$days days left'),
  };
}

/// Stile di «Svuota»: pulsante pieno come gli altri dell'app, con i colori
/// di errore del tema (fondo [ColorScheme.errorContainer], testo e icona
/// [ColorScheme.onErrorContainer]) e un bordo sottile [ColorScheme.error]
/// che lo distingue dal fondo della pagina.
ButtonStyle emptyTrashButtonStyle(ThemeData theme) {
  final scheme = theme.colorScheme;
  return FilledButton.styleFrom(
    minimumSize: const Size.fromHeight(52),
    backgroundColor: scheme.errorContainer,
    foregroundColor: scheme.onErrorContainer,
    iconColor: scheme.onErrorContainer,
    side: BorderSide(color: scheme.error.withValues(alpha: 0.5)),
    textStyle: theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
    ),
  );
}
