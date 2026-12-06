// Controllo dell'albero semantico come lo riceve il ponte di accessibilità
// del motore per PC (shell/platform/common/accessibility_bridge.cc: Windows,
// macOS e Linux).
//
// Il ponte costruisce il suo albero (ui::AXTree di Chromium) solo da
// `childrenInTraversalOrder` e lo aggiorna a pezzi: a ogni aggiornamento
// semantico Flutter manda solo i nodi cambiati. Se un nodo mandato non ha un
// genitore che lo elenca fra i figli (nell'aggiornamento o nell'albero che il
// ponte ha già), l'AXTree rifiuta tutto l'aggiornamento («X will not be in
// the tree and is not the new root») e da lì resta indietro: gli
// aggiornamenti seguenti citano nodi che non ha mai creato («Nodes left
// pending by the update: X») e falliscono a catena fino alla chiusura.
//
// [SpiaSemantica] sta fra Flutter e il motore: registra i nodi di ogni
// aggiornamento, li inoltra senza cambiarli e [ControlloAlberoSemantico]
// rifà i passaggi del ponte su una copia dell'albero. Al primo errore scrive
// tutto quello che serve a trovare il widget: il nodo, chi lo elenca (ordine
// di lettura e ordine dei tocchi), la catena dei genitori in Dart e, per i
// nodi «figli di lettura» di un OverlayPortal, il widget che li ha creati.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Un nodo come arriva al motore.
class NodoInviato {
  NodoInviato(Map<Symbol, dynamic> a)
    : id = a[#id] as int,
      lettura = List<int>.of(a[#childrenInTraversalOrder] as Int32List),
      tocchi = List<int>.of(a[#childrenInHitTestOrder] as Int32List),
      genitoreLettura = (a[#traversalParent] as int?) ?? -1,
      etichetta = a[#label] as String? ?? '',
      suggerimento = a[#tooltip] as String? ?? '',
      valore = a[#value] as String? ?? '',
      identificatore = a[#identifier] as String? ?? '',
      rettangolo = a[#rect] as Rect?;

  final int id;
  final List<int> lettura;
  final List<int> tocchi;
  final int genitoreLettura;
  final String etichetta;
  final String suggerimento;
  final String valore;
  final String identificatore;
  final Rect? rettangolo;

  @override
  String toString() =>
      '#$id «$etichetta»'
      '${suggerimento.isEmpty ? '' : ' tooltip «$suggerimento»'}'
      '${valore.isEmpty ? '' : ' valore «$valore»'}'
      '${identificatore.isEmpty ? '' : ' id «$identificatore»'}'
      ' rett $rettangolo genitoreLettura $genitoreLettura'
      ' lettura $lettura tocchi $tocchi';
}

/// Il costruttore dell'aggiornamento semantico, con la registrazione dei
/// nodi: tutto va al costruttore vero, senza cambiamenti.
class SpiaSemantica implements ui.SemanticsUpdateBuilder {
  SpiaSemantica(this._vero, this._controllo);
  final ui.SemanticsUpdateBuilder _vero;
  final ControlloAlberoSemantico _controllo;
  final Map<int, NodoInviato> _nodi = {};

  @override
  dynamic noSuchMethod(Invocation i) {
    switch (i.memberName) {
      case #updateNode:
        final n = NodoInviato(i.namedArguments);
        _nodi[n.id] = n;
        return Function.apply(_vero.updateNode, const [], i.namedArguments);
      case #updateCustomAction:
        return Function.apply(
          _vero.updateCustomAction,
          const [],
          i.namedArguments,
        );
      case #build:
        try {
          _controllo.lotto(_nodi);
        } catch (e, st) {
          _controllo.scrivi(
            'CONTROLLO_SEMANTICA: errore del controllo $e\n$st',
          );
        }
        return _vero.build();
    }
    return super.noSuchMethod(i);
  }
}

/// Copia dell'albero del ponte del motore e controllo di ogni aggiornamento.
class ControlloAlberoSemantico {
  ControlloAlberoSemantico(this.scrivi, {this.massimoErrori = 12});

  final void Function(String) scrivi;
  final int massimoErrori;

  /// Albero del ponte: nodo → figli (ordine di lettura).
  final Map<int, List<int>> _figli = {};
  final Map<int, int> _padre = {};

  /// Errori trovati (anche oltre [massimoErrori], che limita solo i
  /// resoconti completi).
  int errori = 0;
  final List<String> riassunti = [];

  /// Aggiornamenti controllati.
  int lotti = 0;

  /// Da capo (un albero semantico nuovo, es. una prova nuova).
  void azzera() {
    _figli.clear();
    _padre.clear();
    errori = 0;
    riassunti.clear();
    lotti = 0;
  }

  void _cancella(int id) {
    final f = _figli.remove(id);
    _padre.remove(id);
    if (f == null) return;
    for (final c in f) {
      if (_padre[c] == id) _cancella(c);
    }
  }

  void _imposta(int id, List<int> figli) {
    final vecchi = _figli[id] ?? const <int>[];
    for (final c in vecchi) {
      if (!figli.contains(c) && _padre[c] == id) _cancella(c);
    }
    _figli[id] = List.of(figli);
    for (final c in figli) {
      _padre[c] = id;
    }
  }

  /// Un aggiornamento: i passaggi di AccessibilityBridge::CommitUpdates.
  void lotto(Map<int, NodoInviato> lotto) {
    lotti++;
    // 1. CreateRemoveReparentedNodesUpdate: i figli che cambiano genitore si
    // tolgono prima da quello vecchio (l'AXTree li cancella con i discendenti)
    final togliere = <int, List<int>>{};
    for (final n in lotto.values) {
      for (final c in n.lettura) {
        if (!_figli.containsKey(c)) continue;
        final p = _padre[c];
        if (p == null || p == n.id) continue;
        (togliere[p] ??= List.of(_figli[p]!)).remove(c);
      }
    }
    final errore = <String>[];
    togliere.forEach(_imposta);

    // 2. ordine: genitori prima dei figli (GetSubTreeList); poi i nodi uno
    // per uno come ui::AXTree::Unserialize
    final resto = Map.of(lotto);
    final liste = <List<NodoInviato>>[];
    void sotto(NodoInviato n, List<NodoInviato> out) {
      out.add(n);
      for (final c in n.lettura) {
        final x = resto[c];
        if (x != null) {
          sotto(x, out);
          resto.remove(c);
        }
      }
    }

    while (resto.isNotEmpty) {
      final primo = resto.keys.first;
      final n = resto.remove(primo)!;
      final l = <NodoInviato>[];
      sotto(n, l);
      liste.add(l);
    }
    final ordine = [for (final l in liste.reversed) ...l];
    final inAttesa = <int>{};
    final nuovaRadice = _figli.isEmpty && ordine.isNotEmpty
        ? ordine.first.id
        : null;
    for (final n in ordine) {
      if (!_figli.containsKey(n.id)) {
        if (!inAttesa.remove(n.id) && n.id != nuovaRadice) {
          errore.add('${n.id} will not be in the tree and is not the new root');
          _resoconto(n.id, lotto, errore.first);
          break;
        }
      }
      for (final c in n.lettura) {
        if (!_figli.containsKey(c)) inAttesa.add(c);
      }
      _imposta(n.id, n.lettura);
    }
    if (errore.isEmpty) {
      inAttesa.removeWhere(_figli.containsKey);
      if (inAttesa.isNotEmpty) {
        errore.add('Nodes left pending by the update: ${inAttesa.join(' ')}');
        _resoconto(inAttesa.first, lotto, errore.first);
      }
    }
    if (errore.isNotEmpty) {
      // il motore resta indietro; qui si va avanti come se l'avesse
      // accettato, per vedere gli errori nuovi e non quelli a catena
      for (final n in ordine) {
        _imposta(n.id, n.lettura);
      }
      for (final n in ordine) {
        for (final c in n.lettura) {
          _figli.putIfAbsent(c, () => <int>[]);
          _padre[c] = n.id;
        }
      }
    }
    // controlli in più (non errori del ponte): radice come figlia, figli
    // elencati da due genitori nello stesso aggiornamento
    final visti = <int, int>{};
    for (final n in lotto.values) {
      for (final c in n.lettura) {
        if (c == 0) {
          _breve('nodo 0 (radice) elencato come figlio di ${n.id}', lotto);
        }
        final altro = visti[c];
        if (altro != null && altro != n.id) {
          _breve('nodo $c elencato come figlio da $altro e da ${n.id}', lotto);
        }
        visti[c] = n.id;
      }
    }
  }

  void _breve(String s, Map<int, NodoInviato> lotto) {
    errori++;
    riassunti.add(s);
    if (errori <= massimoErrori) {
      scrivi('CONTROLLO_SEMANTICA: $s (lotto $lotti, ${lotto.length} nodi)');
    }
  }

  void _resoconto(int id, Map<int, NodoInviato> lotto, String errore) {
    errori++;
    final n = lotto[id];
    riassunti.add('$errore: ${n ?? '#$id'}');
    if (errori > massimoErrori) return;
    final b = StringBuffer()
      ..writeln(
        'CONTROLLO_SEMANTICA: errore $errori (lotto $lotti, '
        '${lotto.length} nodi, radice ${lotto.containsKey(0) ? 'sì' : 'no'}): '
        '$errore',
      )
      ..writeln('  nodo: ${n ?? '(non nel lotto)'}');
    for (final x in lotto.values) {
      final l = x.lettura.contains(id);
      final t = x.tocchi.contains(id);
      if (l || t) {
        b.writeln(
          '  elencato da #${x.id} (${l ? 'lettura' : ''}'
          '${l && t ? '+' : ''}${t ? 'tocchi' : ''}): $x',
        );
      }
    }
    final p = _padre[id];
    b.writeln(
      '  nel ponte: ${_figli.containsKey(id) ? 'c\'è' : 'non c\'è'}'
      ', genitore ${p ?? '-'}',
    );
    _dart(id, b);
    scrivi('$b');
  }

  /// Il nodo dal lato di Flutter: genitori, unioni, OverlayPortal.
  void _dart(int id, StringBuffer b) {
    SemanticsNode? trovato;
    final radici = <SemanticsNode>[];
    for (final v in RendererBinding.instance.renderViews) {
      final r = v.owner?.semanticsOwner?.rootSemanticsNode;
      if (r != null) radici.add(r);
    }
    bool visita(SemanticsNode s) {
      if (s.id == id) {
        trovato = s;
        return false;
      }
      s.visitChildren(visita);
      return trovato == null;
    }

    for (final r in radici) {
      visita(r);
    }
    final s = trovato;
    if (s == null) {
      b.writeln('  in Dart: non raggiungibile dalla radice (staccato?)');
      return;
    }
    b.writeln('  in Dart: attaccato ${s.attached}');
    String descr(SemanticsNode x) {
      final d = x.getSemanticsData();
      return '#${x.id} «${d.label}»'
          '${d.tooltip.isEmpty ? '' : ' tooltip «${d.tooltip}»'}'
          ' unito ${x.isMergedIntoParent} unisce '
          '${x.mergeAllDescendantsIntoThisNode}'
          '${x.traversalParentIdentifier == null ? '' : ' genitoreDiLettura ${describeIdentity(x.traversalParentIdentifier)}'}'
          '${x.traversalChildIdentifier == null ? '' : ' figlioDiLettura ${describeIdentity(x.traversalChildIdentifier)}'}'
          ' figli ${x.childrenCount} rett ${x.rect}';
    }

    b.writeln('  catena (dal nodo alla radice):');
    for (SemanticsNode? x = s; x != null; x = x.parent) {
      b.writeln('    ${descr(x)}');
    }
    final tp = s.traversalParent;
    if (tp != null && tp != s.parent) {
      b.writeln('  genitore di lettura: ${descr(tp)}');
      b.writeln('    sua catena:');
      for (SemanticsNode? x = tp.parent; x != null; x = x.parent) {
        b.writeln('      ${descr(x)}');
      }
    }
    // da dove viene: l'OverlayPortal (lo State è l'identificatore)
    for (final ident in [
      s.traversalChildIdentifier,
      s.traversalParentIdentifier,
    ]) {
      if (ident is State && ident.mounted) {
        final tipi = <String>[];
        ident.context.visitAncestorElements((e) {
          tipi.add('${e.widget.runtimeType}');
          return tipi.length < 40;
        });
        b.writeln(
          '  OverlayPortal ${describeIdentity(ident)} dentro: '
          '${tipi.join(' < ')}',
        );
      }
    }
    // in debug: il widget che ha creato il nodo
    if (kDebugMode) {
      RenderObject? proprietario;
      void cerca(RenderObject r) {
        if (proprietario != null) return;
        if (r.debugSemantics?.id == id) {
          proprietario = r;
          return;
        }
        r.visitChildren(cerca);
      }

      for (final v in RendererBinding.instance.renderViews) {
        cerca(v);
      }
      final o = proprietario;
      if (o != null) {
        final c = o.debugCreator;
        b.writeln(
          '  creato da: ${o.runtimeType} '
          '${c is DebugCreator ? c.element.debugGetCreatorChain(40) : c}',
        );
      }
    }
  }
}

/// Binding dell'app con la [SpiaSemantica] (va creato prima di
/// `WidgetsFlutterBinding.ensureInitialized`).
class BindingConControlloSemantica extends WidgetsFlutterBinding {
  BindingConControlloSemantica(this.controllo);
  final ControlloAlberoSemantico controllo;

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      SpiaSemantica(super.createSemanticsUpdateBuilder(), controllo);
}
