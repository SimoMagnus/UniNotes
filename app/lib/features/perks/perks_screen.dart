import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants/text_limits.dart';
import '../../core/feedback/motion.dart' show motion;
import '../../core/i18n/lang.dart';
import '../../core/services/app_services.dart';
import '../../core/services/external_launcher.dart';
import '../../core/theme/app_tokens.dart';
import '../../widgets/common.dart';
import '../../widgets/fit_segmented.dart';
import '../../widgets/glass.dart';
import '../../widgets/section_active.dart';
import '../../utils/dates.dart' show formatDmy;
import 'perks.dart';

/// Quali vantaggi si vedono: quelli per tutti gli studenti, quelli che
/// dipendono dall'ateneo o le biblioteche digitali.
enum PerksView { forAll, university, libraries }

/// «Vantaggi da studente»: offerte gratuite o scontate con l'email
/// universitaria. Due schede, «Per tutti gli studenti» (divisi per
/// categoria, senza una voce «Tutti»: con la ricerca si cerca in tutte) e
/// «Dal tuo ateneo» (solo dove l'ateneo ha un accordo), più la scheda
/// «Biblioteche digitali» (risorse con le credenziali del proprio ateneo e
/// biblioteche ad accesso aperto). Toccando una card si vedono condizioni,
/// durata e il link alla pagina ufficiale.
class PerksScreen extends StatefulWidget {
  const PerksScreen({
    super.key,
    this.data,
    this.clock,
    this.libraries,
    this.universityId,
    this.universityName,
  });

  /// Dati già pronti (prove); altrimenti si leggono dall'asset.
  final PerksData? data;

  /// Biblioteche digitali già pronte (prove); altrimenti dall'asset.
  final LibrariesData? libraries;

  /// Ateneo dello studente (prove); altrimenti quello del profilo.
  final String? universityId;
  final String? universityName;

  /// Oggi (le prove lo fissano): le offerte scadute non si mostrano.
  final DateTime Function()? clock;

  @override
  State<PerksScreen> createState() => _PerksScreenState();
}

class _PerksScreenState extends State<PerksScreen>
    with SectionReturn<PerksScreen>, WidgetsBindingObserver {
  late final Future<PerksData> _data = widget.data != null
      ? Future.value(widget.data)
      : PerksData.load();

  /// Letta solo quando si apre la scheda «Biblioteche digitali».
  late final Future<LibrariesData> _libs = widget.libraries != null
      ? Future.value(widget.libraries)
      : LibrariesData.load();
  final _search = TextEditingController();
  PerksView _view = PerksView.forAll;
  String? _category;
  String _query = '';

  /// Card aperte, per nome: lo stato segue il vantaggio (non la posizione
  /// nella lista) e resta anche scorrendo, cambiando categoria o cercando.
  final Set<String> _open = {};

  Widget _card(Perk p, IconData icon) => PerkCard(
    key: ValueKey(p.name),
    perk: p,
    icon: icon,
    open: _open.contains(p.name),
    onToggle: () => setState(() => _open.remove(p.name) || _open.add(p.name)),
  );

  /// Offerte da confermare: in fondo a ogni elenco, oppure nascoste.
  bool _showUnconfirmed = true;

  /// Prima le offerte confermate, poi quelle da confermare (nello stesso
  /// ordine di prima); senza [_showUnconfirmed] solo le confermate.
  PerksData _ordered(PerksData d) {
    List<Perk> order(List<Perk> l) => [
      for (final p in l)
        if (p.official) p,
      if (_showUnconfirmed)
        for (final p in l)
          if (!p.official) p,
    ];
    return PerksData(
      updated: d.updated,
      categories: d.categories,
      forAll: order(d.forAll),
      university: order(d.university),
    );
  }

  /// Ritorno nella sezione (resta viva nascosta anche per giorni, con l'app
  /// aperta): la ricostruzione rifà il filtro delle offerte scadute.
  @override
  void onSectionReturn() {}

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  /// App tornata in primo piano con la sezione già aperta: stesso filtro.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Vantaggi da studente', 'Student perks'))),
      body: FutureBuilder<PerksData>(
        future: _data,
        builder: (context, snap) {
          if (snap.hasError) {
            return EmptyState(
              icon: Icons.error_outline,
              message: tr(
                'Impossibile leggere l\'elenco dei vantaggi.',
                'Could not read the list of perks.',
              ),
            );
          }
          final d = snap.data;
          if (d == null) return const DelayedSpinner();
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: _content(context, d),
              ),
            ),
          );
        },
      ),
    );
  }

  List<Widget> _content(BuildContext context, PerksData all) {
    final active = all.activeOn(
      DateUtils.dateOnly(widget.clock?.call() ?? DateTime.now()),
    );
    final unconfirmed = [
      ...active.forAll,
      ...active.university,
    ].where((p) => !p.official).length;
    final d = _ordered(active);
    final t = context.tokens;
    final category = _category ?? d.categories.first.id;
    final forAll = d.forAll.where((p) => p.matches(_query)).toList();
    final university = d.university.where((p) => p.matches(_query)).toList();
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Text(
          tr(
            'Offerte gratuite o scontate per chi studia in un\'università '
                'italiana. Elenco aggiornato il ${d.updated}.',
            'Free or discounted offers for people studying at an Italian '
                'university. List updated on ${d.updated}.',
          ),
          style: TextStyle(fontSize: 13, color: t.textSecondary),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: FitSegmentedButton<PerksView>(
          key: const Key('perks-view'),
          showSelectedIcon: false,
          segments: [
            FitSegment(
              value: PerksView.forAll,
              label: tr('Per tutti', 'For everyone'),
            ),
            FitSegment(
              value: PerksView.university,
              label: tr('Dal tuo ateneo', 'From your university'),
            ),
            FitSegment(
              value: PerksView.libraries,
              label: tr('Biblioteche digitali', 'Digital libraries'),
            ),
          ],
          selected: {_view},
          onSelectionChanged: (s) => setState(() => _view = s.first),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: TextField(
          key: const Key('perks-search'),
          controller: _search,
          onChanged: (v) => setState(() => _query = v.trim()),
          inputFormatters: TextLimits.max(TextLimits.search),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search),
            hintText: tr('Cerca un servizio', 'Search for a service'),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: tr('Cancella', 'Clear'),
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _search.clear();
                      setState(() => _query = '');
                    },
                  ),
          ),
        ),
      ),
      // offerte da confermare: in fondo a ogni elenco, si possono nascondere
      if (unconfirmed > 0 && _view != PerksView.libraries)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FilterChip(
              key: const Key('perks-show-unconfirmed'),
              avatar: Icon(Icons.info_outline, size: 16, color: t.warning),
              label: Text(
                tr(
                  'Anche da confermare ($unconfirmed)',
                  'Include unconfirmed ($unconfirmed)',
                ),
              ),
              tooltip: tr(
                'Condizioni non lette tutte sulla pagina del fornitore o '
                    'da controllare con il tuo ateneo: compaiono in fondo',
                'Conditions not all read on the provider\'s page or '
                    'to be checked with your university: they appear at the bottom',
              ),
              selected: _showUnconfirmed,
              onSelected: (v) => setState(() => _showUnconfirmed = v),
            ),
          ),
        ),
      if (_view == PerksView.forAll)
        ..._forAll(context, d, forAll, category)
      else if (_view == PerksView.university)
        ..._university(context, d, university)
      else
        _libraries(context),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        child: Text(
          tr(
            'UniNotes non è collegata a questi servizi: prezzi e condizioni li '
                'decidono i fornitori e possono cambiare. Prima di abbonarti leggi '
                'la pagina ufficiale.',
            'UniNotes is not affiliated with these services: prices and '
                'conditions are set by the providers and may change. Read the '
                'official page before subscribing.',
          ),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: t.textMuted),
        ),
      ),
    ];
  }

  List<Widget> _forAll(
    BuildContext context,
    PerksData d,
    List<Perk> matching,
    String category,
  ) {
    // con la ricerca si cerca in tutte le categorie, divise per titolo
    if (_query.isNotEmpty) {
      if (matching.isEmpty) {
        return [
          _noResults(
            d.university.where((p) => p.matches(_query)).length,
            PerksView.university,
          ),
        ];
      }
      return [
        for (final c in d.categories)
          if (matching.any((p) => p.category == c.id)) ...[
            _GroupTitle(c.name),
            for (final p in matching.where((p) => p.category == c.id))
              _card(p, perkIcon(c.icon)),
          ],
        // es. «Adobe»: il prezzo per studenti qui, la licenza gratuita
        // dell'ateneo nell'altra scheda
        _alsoInOther(
          d.university.where((p) => p.matches(_query)).length,
          PerksView.university,
        ),
      ];
    }
    final cat = d.categories.firstWhere(
      (c) => c.id == category,
      orElse: () => d.categories.first,
    );
    return [
      SingleChildScrollView(
        // la riga delle categorie ricorda dove era (la lista la ricrea)
        key: const PageStorageKey('perks-chips'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Row(
          children: [
            for (final c in d.categories)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(
                  key: Key('perks-cat-${c.id}'),
                  showCheckmark: false,
                  avatar: Icon(perkIcon(c.icon), size: 16),
                  label: Text(
                    '${c.name} '
                    '${d.forAll.where((p) => p.category == c.id).length}',
                  ),
                  selected: c.id == cat.id,
                  onSelected: (_) => setState(() => _category = c.id),
                ),
              ),
          ],
        ),
      ),
      for (final p in d.forAll.where((p) => p.category == cat.id))
        _card(p, perkIcon(cat.icon)),
    ];
  }

  List<Widget> _university(
    BuildContext context,
    PerksData d,
    List<Perk> matching,
  ) {
    final t = context.tokens;
    return [
      GlassCard(
        inner: true,
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: DefaultTextStyle.merge(
            style: TextStyle(fontSize: 13, color: t.textSecondary),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(
                    'Questi vantaggi li dà il tuo ateneo, solo se ha un accordo '
                        'con il fornitore. Per sapere se ce li hai:',
                    'These perks come from your university, only if it has an '
                        'agreement with the provider. To find out if you have them:',
                  ),
                  style: TextStyle(color: t.textPrimary),
                ),
                const SizedBox(height: 6),
                Text(
                  tr(
                    '1. cerca nel sito dell\'ateneo «Servizi informatici», '
                        '«Software per gli studenti», «Convenzioni» o «Biblioteca '
                        'digitale»;',
                    '1. look on your university\'s website for "IT services", '
                        '"Software for students", "Agreements" or "Digital '
                        'library";',
                  ),
                ),
                Text(
                  tr(
                    '2. prova ad accedere con l\'email dell\'ateneo sulla pagina '
                        'del servizio;',
                    '2. try signing in with your university email on the '
                        'service\'s page;',
                  ),
                ),
                Text(
                  tr(
                    '3. chiedi al servizio informatico (help desk) del tuo '
                        'ateneo.',
                    '3. ask your university\'s IT service (help desk).',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      if (matching.isEmpty)
        _noResults(
          d.forAll.where((p) => p.matches(_query)).length,
          PerksView.forAll,
        ),
      for (final p in matching) _card(p, Icons.account_balance_outlined),
      if (_query.isNotEmpty && matching.isNotEmpty)
        _alsoInOther(
          d.forAll.where((p) => p.matches(_query)).length,
          PerksView.forAll,
        ),
    ];
  }

  /// Ateneo dello studente: quello passato alla schermata (prove) o quello
  /// del profilo; nessuno se il profilo non c'è.
  ({String? id, String? name}) _myUniversity() {
    if (widget.universityId != null) {
      return (id: widget.universityId, name: widget.universityName);
    }
    try {
      final p = context.read<AppServices>().profile.value;
      return (id: p?.universityId, name: p?.universityName);
    } on ProviderNotFoundException {
      return (id: null, name: null);
    }
  }

  Widget _libraryCard(Perk p, IconData icon) {
    final key = 'biblioteca:${p.name}';
    return PerkCard(
      key: ValueKey(key),
      perk: p,
      icon: icon,
      library: true,
      open: _open.contains(key),
      onToggle: () => setState(() => _open.remove(key) || _open.add(key)),
    );
  }

  /// «Biblioteche digitali»: prima le risorse del proprio ateneo (con le sue
  /// credenziali), poi le biblioteche ad accesso aperto per tutti.
  Widget _libraries(BuildContext context) => FutureBuilder<LibrariesData>(
    future: _libs,
    builder: (context, snap) {
      if (snap.hasError) {
        return _empty(
          tr(
            'Impossibile leggere l\'elenco delle biblioteche.',
            'Could not read the list of libraries.',
          ),
        );
      }
      final d = snap.data;
      if (d == null) return const DelayedSpinner();
      final t = context.tokens;
      final me = _myUniversity();
      final all = d.forUniversity(me.id);
      final mine = all.where((p) => p.matches(_query)).toList();
      final open = d.forAll.where((p) => p.matches(_query)).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Text(
              tr(
                'E-book, riviste e banche dati che puoi usare con le '
                    'credenziali del tuo ateneo, e biblioteche ad accesso '
                    'aperto per tutti. Pagine controllate il ${d.updated}.',
                'E-books, journals and databases you can use with your '
                    'university credentials, and open access libraries for '
                    'everyone. Pages checked on ${d.updated}.',
              ),
              style: TextStyle(fontSize: 13, color: t.textSecondary),
            ),
          ),
          _GroupTitle(
            me.name == null
                ? tr('Dal tuo ateneo', 'From your university')
                : tr(
                    'Dal tuo ateneo · ${me.name}',
                    'From your university · ${me.name}',
                  ),
          ),
          if (me.id == null)
            _empty(
              tr(
                'Scegli il tuo ateneo nel profilo per vedere le sue '
                    'biblioteche digitali.',
                'Choose your university in your profile to see its digital '
                    'libraries.',
              ),
            )
          else if (all.isEmpty)
            _empty(
              tr(
                'Per il tuo ateneo non abbiamo trovato pagine pubbliche sulle '
                    'risorse digitali: chiedi alla biblioteca del tuo ateneo.',
                'We found no public pages about your university\'s digital '
                    'resources: ask your university library.',
              ),
            )
          else if (mine.isEmpty)
            _empty(tr('Nessuna risorsa trovata.', 'No resources found.'))
          else
            for (final p in mine)
              _libraryCard(p, Icons.account_balance_outlined),
          _GroupTitle(
            tr('Ad accesso aperto, per tutti', 'Open access, for everyone'),
          ),
          if (open.isEmpty)
            _empty(tr('Nessuna risorsa trovata.', 'No resources found.'))
          else
            for (final p in open) _libraryCard(p, Icons.menu_book_outlined),
        ],
      );
    },
  );

  /// Ricerca senza risultati in questa scheda: se ce ne sono nell'altra lo
  /// dice, con il pulsante per passarci (es. «Canva» è solo tramite l'ateneo).
  Widget _noResults(int inOther, PerksView other) {
    if (inOther == 0) {
      return _empty(tr('Nessun servizio trovato.', 'No services found.'));
    }
    final name = other == PerksView.university
        ? tr('Dal tuo ateneo', 'From your university')
        : tr('Per tutti', 'For everyone');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
      child: Column(
        children: [
          Text(
            tr('Nessun servizio in questa scheda.', 'No services in this tab.'),
            textAlign: TextAlign.center,
            style: TextStyle(color: context.tokens.textMuted),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const Key('perks-other-tab'),
            onPressed: () => setState(() => _view = other),
            child: Text(
              inOther == 1
                  ? tr('1 risultato in «$name»', '1 result in "$name"')
                  : tr(
                      '$inOther risultati in «$name»',
                      '$inOther results in "$name"',
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// Sotto i risultati di una ricerca: quanti altri ce ne sono nell'altra
  /// scheda, con il pulsante per passarci (niente se non ce ne sono).
  Widget _alsoInOther(int inOther, PerksView other) {
    if (inOther == 0) return const SizedBox.shrink();
    final name = other == PerksView.university
        ? tr('Dal tuo ateneo', 'From your university')
        : tr('Per tutti', 'For everyone');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Center(
        child: TextButton(
          key: const Key('perks-also-other-tab'),
          onPressed: () => setState(() => _view = other),
          child: Text(
            inOther == 1
                ? tr('Anche 1 risultato in «$name»', 'Also 1 result in "$name"')
                : tr(
                    'Anche $inOther risultati in «$name»',
                    'Also $inOther results in "$name"',
                  ),
          ),
        ),
      ),
    );
  }

  Widget _empty(String message) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
    child: Text(
      message,
      textAlign: TextAlign.center,
      style: TextStyle(color: context.tokens.textMuted),
    ),
  );
}

/// Testo del pulsante sotto un'offerta: dice dove porta. Le piattaforme
/// che verificano lo status di studente non sono la pagina del fornitore.
String perkLinkLabel(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  bool on(String domain) => host == domain || host.endsWith('.$domain');
  if (on('myunidays.com')) return tr('Apri su UNiDAYS', 'Open on UNiDAYS');
  if (on('studentbeans.com')) {
    return tr('Apri su Student Beans', 'Open on Student Beans');
  }
  if (on('sheerid.com')) return tr('Apri su SheerID', 'Open on SheerID');
  if (on('isic.it')) return tr('Apri su ISIC', 'Open on ISIC');
  return tr("Pagina dell'offerta", 'Offer page');
}

/// Icona di una categoria (nome dell'asset dei vantaggi).
IconData perkIcon(String name) => switch (name) {
  'code' => Icons.code,
  'spark' => Icons.auto_awesome_outlined,
  'doc' => Icons.description_outlined,
  'music' => Icons.headphones_outlined,
  'bag' => Icons.shopping_bag_outlined,
  'plane' => Icons.flight_outlined,
  _ => Icons.local_offer_outlined,
};

class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
}

/// Card di un vantaggio: nome, prezzo in breve e descrizione; toccandola si
/// aprono condizioni, durata, per chi è (o dove c'è) e il link alla pagina
/// ufficiale.
class PerkCard extends StatefulWidget {
  const PerkCard({
    super.key,
    required this.perk,
    required this.icon,
    required this.open,
    required this.onToggle,
    this.library = false,
  });
  final Perk perk;
  final IconData icon;

  /// Biblioteca digitale: dettagli con «Costo» e «Come si accede».
  final bool library;

  /// Aperta: si vedono i dettagli (lo stato lo tiene la schermata).
  final bool open;
  final VoidCallback onToggle;

  @override
  State<PerkCard> createState() => _PerkCardState();
}

class _PerkCardState extends State<PerkCard> {
  Perk get p => widget.perk;

  Future<void> _openPage() async {
    final r = await ExternalLauncher.openUrl(p.url);
    if (mounted) showLaunchResult(context, r);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // solo l'intestazione: i dettagli aperti restano nodi a parte (non
          // finiscono nell'etichetta del pulsante «apri/chiudi»)
          Semantics(
            container: true,
            button: true,
            expanded: widget.open,
            child: InkWell(
              onTap: widget.onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: t.innerCard,
                        border: Border.all(color: t.innerBorder),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(widget.icon, size: 18, color: t.cyan),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: t.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text.rich(
                            TextSpan(
                              text: p.shortPrice,
                              children: [
                                // condizioni non lette tutte sulla pagina
                                // del fornitore: si vede anche a card chiusa
                                if (!p.official)
                                  TextSpan(
                                    text: tr(
                                      ' · da confermare',
                                      ' · unconfirmed',
                                    ),
                                    style: TextStyle(color: t.warning),
                                  ),
                              ],
                            ),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: t.cyan,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            p.what,
                            maxLines: widget.open ? null : 2,
                            overflow: widget.open
                                ? null
                                : TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: t.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: widget.open ? 0.5 : 0,
                      duration: motion(
                        context,
                        const Duration(milliseconds: 200),
                      ),
                      child: Icon(Icons.expand_more, color: t.textMuted),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.open) _details(context),
        ],
      ),
    );
  }

  Widget _details(BuildContext context) {
    final t = context.tokens;
    final rows = <(String, String)>[
      widget.library
          ? (tr('Costo', 'Cost'), p.price)
          : (tr('Prezzo', 'Price'), p.price),
      if (p.coverage != null) (tr('Dove c\'è', 'Where available'), p.coverage!),
      widget.library
          ? (tr('Come si accede', 'How to access'), p.howTo)
          : (tr('Come si ottiene', 'How to get it'), p.howTo),
      if (p.duration != null) (tr('Durata', 'Duration'), p.duration!),
      if (p.who != null) (tr('Per chi', 'Who it is for'), p.who!),
      if (p.expires != null)
        (
          tr('Offerta disponibile fino al', 'Offer available until'),
          formatDmy(p.expires!),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GlassCard(
            inner: true,
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, (label, value)) in rows.indexed) ...[
                    if (i > 0) const SizedBox(height: 8),
                    Text(
                      label.toUpperCase(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                        color: t.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      style: TextStyle(fontSize: 13, color: t.textPrimary),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    p.official ? Icons.verified_outlined : Icons.info_outline,
                    size: 16,
                    color: p.official ? t.success : t.warning,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      widget.library
                          ? tr(
                              'Pagina controllata il ${p.checked}',
                              'Page checked on ${p.checked}',
                            )
                          : p.official
                          ? tr(
                              'Condizioni controllate il ${p.checked}',
                              'Conditions checked on ${p.checked}',
                            )
                          : p.coverage != null
                          ? tr(
                              'Da confermare con il tuo ateneo (controllo del '
                                  '${p.checked})',
                              'To be confirmed with your university (checked '
                                  'on ${p.checked})',
                            )
                          : tr(
                              'Da confermare: non tutte le condizioni sono '
                                  'scritte sulla pagina del fornitore (controllo '
                                  'del ${p.checked})',
                              'To be confirmed: not all conditions are '
                                  'written on the provider\'s page (checked '
                                  'on ${p.checked})',
                            ),
                      style: TextStyle(fontSize: 12, color: t.textSecondary),
                    ),
                  ),
                ],
              ),
              if (p.url.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _openPage,
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(
                    widget.library
                        ? tr('Apri la pagina', 'Open the page')
                        : p.linkLabel ?? perkLinkLabel(p.url),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
