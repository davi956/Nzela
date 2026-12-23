import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'config.dart';

const navy = Color(0xFF14213D), yel = Color(0xFFFFC627);
const grn = Color(0xFF1B7F4B), org = Color(0xFFA85400), red = Color(0xFFC62828);
final center = LatLng(-4.3217, 15.3125);
const dm = Distance();

class Rep {
  final LatLng p;
  final String type, sev, by;
  final DateTime t;
  Rep(this.p, this.type, this.sev, this.t, [this.by = '']);
}

class Opt {
  final List<LatLng> pts;
  final double min, km;
  final int pen;
  Opt(this.pts, this.min, this.km, this.pen);
  double get total => min + pen;
}

final localReps = <Rep>[];
String get fs =>
    'https://firestore.googleapis.com/v1/projects/$firestoreProjectId/databases/(default)/documents/reports';

Color sevColor(String s) => s == 'Bloqué' ? red : (s == 'Lent' ? org : grn);

Future<LatLng> locate() async {
  try {
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      return center;
    }
    final x = await Geolocator.getCurrentPosition();
    return LatLng(x.latitude, x.longitude);
  } catch (_) {
    return center;
  }
}

Future<List<Rep>> loadReports() async {
  final cut = DateTime.now().subtract(const Duration(hours: 2));
  if (firestoreProjectId.isEmpty) {
    return localReps.where((r) => r.t.isAfter(cut)).toList();
  }
  try {
    final r = await http.get(Uri.parse('$fs?key=$firebaseApiKey&pageSize=300'));
    final docs = (jsonDecode(r.body)['documents'] ?? []) as List;
    return docs
        .map((d) {
          final f = d['fields'];
          return Rep(
              LatLng((f['lat']['doubleValue'] as num).toDouble(),
                  (f['lng']['doubleValue'] as num).toDouble()),
              f['type']['stringValue'],
              f['sev']['stringValue'],
              DateTime.parse(f['t']['stringValue']),
              f['by']?['stringValue'] ?? '');
        })
        .where((x) => x.t.isAfter(cut))
        .toList();
  } catch (_) {
    return [];
  }
}

Future<bool> sendReport(Rep r) async {
  if (firestoreProjectId.isEmpty) {
    localReps.add(r);
    return true;
  }
  try {
    final res = await http.post(Uri.parse('$fs?key=$firebaseApiKey'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'fields': {
            'lat': {'doubleValue': r.p.latitude},
            'lng': {'doubleValue': r.p.longitude},
            'type': {'stringValue': r.type},
            'sev': {'stringValue': r.sev},
            'by': {'stringValue': r.by},
            't': {'stringValue': r.t.toUtc().toIso8601String()},
          }
        }));
    return res.statusCode == 200;
  } catch (_) {
    return false;
  }
}

Future<LatLng?> geocode(String q) async {
  final u = Uri.https('nominatim.openstreetmap.org', '/search',
      {'q': '$q, Kinshasa', 'format': 'json', 'limit': '1'});
  final l = jsonDecode((await http.get(u, headers: {'User-Agent': 'nzela-app'})).body) as List;
  if (l.isEmpty) return null;
  return LatLng(double.parse(l[0]['lat']), double.parse(l[0]['lon']));
}

Future<List<Opt>> routes(LatLng a, LatLng b, List<Rep> reps) async {
  final u =
      'https://router.project-osrm.org/route/v1/driving/${a.longitude},${a.latitude};${b.longitude},${b.latitude}?alternatives=3&overview=full&geometries=geojson';
  final j = jsonDecode((await http.get(Uri.parse(u))).body);
  final out = <Opt>[];
  for (final r in j['routes']) {
    final pts = (r['geometry']['coordinates'] as List)
        .map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
        .toList();
    var pen = 0;
    for (final x in reps) {
      if (pts.any((p) => dm.as(LengthUnit.Meter, p, x.p) < 150)) {
        pen += x.sev == 'Bloqué' ? 25 : (x.sev == 'Lent' ? 12 : 5);
      }
    }
    out.add(Opt(pts, (r['duration'] as num) / 60, (r['distance'] as num) / 1000, pen));
  }
  out.sort((x, y) => x.total.compareTo(y.total));
  return out;
}

Future<SharedPreferences> get sp => SharedPreferences.getInstance();
const places = ['Gombe', 'Gare centrale', 'Limete', 'Ngaliema', 'Aéroport de N’djili', 'Marché central', 'UPN', 'Université de Kinshasa', 'Matete', 'Lemba'];

void main() => runApp(const NzelaApp());

class NzelaApp extends StatelessWidget {
  const NzelaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Nzela',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(useMaterial3: true, colorScheme: ColorScheme.fromSeed(seedColor: navy, primary: navy)),
        home: const Shell(),
      );
}

Widget trafficMap(LatLng c, {MapController? mc, List<Marker> markers = const [], List<Polyline> lines = const []}) =>
    FlutterMap(
      mapController: mc,
      options: MapOptions(initialCenter: c, initialZoom: 14),
      children: [
        TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.nzela.app'),
        PolylineLayer(polylines: lines),
        MarkerLayer(markers: markers),
      ],
    );

Marker pin(LatLng p, IconData i, Color c) => Marker(point: p, width: 32, height: 32, child: Icon(i, color: c, size: 30));

Widget jam(Color c, String a, String b, String t, {VoidCallback? tap, bool sel = false}) => ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      tileColor: sel ? const Color(0xFFEAF0FA) : null,
      onTap: tap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: Container(width: 8, height: 40, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(4))),
      title: Text(a, style: const TextStyle(fontWeight: FontWeight.bold)),
      subtitle: Text(b),
      trailing: Text(t, style: TextStyle(color: c, fontWeight: FontWeight.bold)),
    );

Widget bigButton(String t, VoidCallback f, {bool dark = false}) => FilledButton(
      style: FilledButton.styleFrom(
          backgroundColor: dark ? navy : yel,
          foregroundColor: dark ? Colors.white : navy,
          minimumSize: const Size.fromHeight(56),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
      onPressed: f,
      child: Text(t),
    );

Widget sheet(List<Widget> kids) => Container(
      padding: const EdgeInsets.all(20),
      decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: kids),
    );

Future<T?> go<T>(BuildContext c, Widget w) => Navigator.push<T>(c, MaterialPageRoute(builder: (_) => w));

List<Rep> nearest(LatLng h, List<Rep> r) => [...r]..sort((a, b) => dm.as(LengthUnit.Meter, h, a.p).compareTo(dm.as(LengthUnit.Meter, h, b.p)));

Widget repTile(LatLng h, Rep r) {
  final km = dm.as(LengthUnit.Meter, h, r.p) / 1000;
  final m = DateTime.now().difference(r.t).inMinutes;
  return jam(sevColor(r.sev), r.type, 'à ${km.toStringAsFixed(1)} km, ${r.sev}${r.by.isEmpty ? '' : ', par ${r.by}'}', 'il y a $m min');
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int tab = 0;
  LatLng? pos;
  List<Rep> reps = [];
  String pseudo = '';
  Timer? timer;
  final mc = MapController();

  @override
  void initState() {
    super.initState();
    init();
    timer = Timer.periodic(const Duration(seconds: 60), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> init() async {
    pseudo = (await sp).getString('pseudo') ?? '';
    await relocate();
    await refresh();
  }

  Future<void> relocate() async {
    final p = await locate();
    if (!mounted) return;
    setState(() => pos = p);
    try {
      mc.move(p, 15);
    } catch (_) {}
  }

  Future<void> refresh() async {
    final r = await loadReports();
    if (mounted) setState(() => reps = r);
  }

  LatLng get here => pos ?? center;

  Future<void> report() async {
    final ok = await go<bool>(context, ReportScreen(here, pseudo));
    if (ok == true) refresh();
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      MapTab(here: here, reps: reps, mc: mc, onLocate: relocate, onRefresh: refresh, onReport: report),
      RouteTab(here: here, reps: reps),
      AlertsTab(here: here, reps: reps, onRefresh: refresh, onReport: report),
      ProfileTab(
          pseudo: pseudo,
          onSave: (v) async {
            await (await sp).setString('pseudo', v);
            setState(() => pseudo = v);
          }),
    ];
    return Scaffold(
      body: pages[tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.map_outlined), label: 'Carte'),
          NavigationDestination(icon: Icon(Icons.alt_route), label: 'Itinéraire'),
          NavigationDestination(icon: Icon(Icons.warning_amber), label: 'Alertes'),
          NavigationDestination(icon: Icon(Icons.person_outline), label: 'Profil'),
        ],
      ),
    );
  }
}

class MapTab extends StatelessWidget {
  final LatLng here;
  final List<Rep> reps;
  final MapController mc;
  final VoidCallback onLocate, onRefresh, onReport;
  const MapTab({super.key, required this.here, required this.reps, required this.mc, required this.onLocate, required this.onRefresh, required this.onReport});

  @override
  Widget build(BuildContext context) {
    final near = nearest(here, reps);
    return Stack(children: [
      trafficMap(here, mc: mc, markers: [
        pin(here, Icons.my_location, Colors.blue),
        ...reps.map((r) => pin(r.p, Icons.warning_rounded, sevColor(r.sev))),
      ]),
      SafeArea(
          child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          TextField(
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Où allez-vous ?',
              filled: true,
              fillColor: Colors.white,
              prefixIcon: const Icon(Icons.search),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
            ),
            onSubmitted: (v) {
              if (v.trim().isNotEmpty) go(context, RouteScreen(v.trim(), here, reps));
            },
          ),
          const SizedBox(height: 12),
          Align(
              alignment: Alignment.centerRight,
              child: Column(children: [
                FloatingActionButton.small(heroTag: 'loc', onPressed: onLocate, child: const Icon(Icons.my_location)),
                const SizedBox(height: 8),
                FloatingActionButton.small(heroTag: 'ref', onPressed: onRefresh, child: const Icon(Icons.refresh)),
              ])),
        ]),
      )),
      Align(
          alignment: Alignment.bottomCenter,
          child: sheet([
            const Text('Bouchons signalés près de vous', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            if (near.isEmpty)
              const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('Aucun signalement récent. Soyez le premier à en faire un.')),
            ...near.take(2).map((r) => repTile(here, r)),
            const SizedBox(height: 8),
            bigButton('Signaler un bouchon', onReport),
          ])),
    ]);
  }
}

class RouteTab extends StatefulWidget {
  final LatLng here;
  final List<Rep> reps;
  const RouteTab({super.key, required this.here, required this.reps});
  @override
  State<RouteTab> createState() => _RouteTabState();
}

class _RouteTabState extends State<RouteTab> {
  final c = TextEditingController();
  List<String> recents = [];

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final r = (await sp).getStringList('recents') ?? [];
    if (mounted) setState(() => recents = r);
  }

  Future<void> open(String d) async {
    if (d.trim().isEmpty) return;
    await go(context, RouteScreen(d.trim(), widget.here, widget.reps));
    load();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: ListView(padding: const EdgeInsets.all(20), children: [
          const Text('Où allez-vous ?', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
          const SizedBox(height: 16),
          TextField(
            controller: c,
            textInputAction: TextInputAction.search,
            onSubmitted: open,
            decoration: InputDecoration(
              hintText: 'Quartier, avenue, lieu',
              prefixIcon: const Icon(Icons.flag_outlined),
              suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward), onPressed: () => open(c.text)),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
          const SizedBox(height: 24),
          const Text('Lieux fréquents', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: places.map((p) => ActionChip(label: Text(p), onPressed: () => open(p))).toList()),
          if (recents.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('Récents', style: TextStyle(fontWeight: FontWeight.bold)),
            ...recents.map((r) => ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.history), title: Text(r), onTap: () => open(r))),
          ],
        ]),
      );
}

class AlertsTab extends StatelessWidget {
  final LatLng here;
  final List<Rep> reps;
  final Future<void> Function() onRefresh;
  final VoidCallback onReport;
  const AlertsTab({super.key, required this.here, required this.reps, required this.onRefresh, required this.onReport});

  @override
  Widget build(BuildContext context) {
    final l = [...reps]..sort((a, b) => b.t.compareTo(a.t));
    return SafeArea(
      child: Column(children: [
        const Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Align(alignment: Alignment.centerLeft, child: Text('Alertes en cours', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800)))),
        Expanded(
            child: RefreshIndicator(
                onRefresh: onRefresh,
                child: ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  if (l.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Aucune alerte dans les 2 dernières heures. Tirez vers le bas pour actualiser.')),
                  ...l.map((r) => repTile(here, r)),
                ]))),
        Padding(padding: const EdgeInsets.all(16), child: bigButton('Signaler un bouchon', onReport)),
      ]),
    );
  }
}

class ProfileTab extends StatefulWidget {
  final String pseudo;
  final Future<void> Function(String) onSave;
  const ProfileTab({super.key, required this.pseudo, required this.onSave});
  @override
  State<ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends State<ProfileTab> {
  late final c = TextEditingController(text: widget.pseudo);

  @override
  void didUpdateWidget(ProfileTab old) {
    super.didUpdateWidget(old);
    if (c.text.isEmpty) c.text = widget.pseudo;
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          Center(child: ClipRRect(borderRadius: BorderRadius.circular(24), child: Image.asset('assets/icon.png', width: 96, height: 96))),
          const SizedBox(height: 12),
          const Center(child: Text('Nzela', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800))),
          const Center(child: Text('La route avant de partir.')),
          const SizedBox(height: 28),
          TextField(controller: c, decoration: InputDecoration(labelText: 'Votre pseudo', border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)))),
          const SizedBox(height: 12),
          bigButton('Enregistrer', () async {
            final m = ScaffoldMessenger.of(context);
            await widget.onSave(c.text.trim());
            m.showSnackBar(const SnackBar(content: Text('Profil enregistré')));
          }, dark: true),
          const SizedBox(height: 28),
          const Text('Votre pseudo apparaît sur vos signalements.\n\nCartes : OpenStreetMap. Itinéraires : OSRM. Les bouchons affichés sont ceux signalés par les utilisateurs pendant les 2 dernières heures.\n\nVersion 1.2.0'),
        ]),
      );
}

class ReportScreen extends StatefulWidget {
  final LatLng pos;
  final String by;
  const ReportScreen(this.pos, this.by, {super.key});
  @override
  State<ReportScreen> createState() => _ReportState();
}

class _ReportState extends State<ReportScreen> {
  String type = 'Bouchon', sev = 'Lent';
  Widget chips(List<String> l, String cur, void Function(String) f) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: l.map((t) => ChoiceChip(label: Text(t), selected: cur == t, onSelected: (_) => f(t))).toList());

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Que se passe-t-il ?')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            chips(['Bouchon', 'Accident', 'Route inondée', 'Camion en panne', 'Travaux', 'Route fermée'], type, (t) => setState(() => type = t)),
            const SizedBox(height: 24),
            const Text('Gravité', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            chips(['Léger', 'Lent', 'Bloqué'], sev, (t) => setState(() => sev = t)),
            const Spacer(),
            bigButton('Envoyer le signalement', () async {
              final m = ScaffoldMessenger.of(context);
              final nav = Navigator.of(context);
              final ok = await sendReport(Rep(widget.pos, type, sev, DateTime.now().toUtc(), widget.by));
              m.showSnackBar(SnackBar(content: Text(ok ? 'Signalement envoyé : $type ($sev)' : 'Envoi impossible. Vérifiez internet.')));
              if (ok) nav.pop(true);
            }),
          ]),
        ),
      );
}

class RouteScreen extends StatefulWidget {
  final String dest;
  final LatLng from;
  final List<Rep> reps;
  const RouteScreen(this.dest, this.from, this.reps, {super.key});
  @override
  State<RouteScreen> createState() => _RouteState();
}

class _RouteState extends State<RouteScreen> {
  List<Opt>? opts;
  LatLng? to;
  String? err;
  int sel = 0;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final d = await geocode(widget.dest);
      if (d == null) {
        if (mounted) setState(() => err = 'Lieu introuvable. Essayez un autre nom.');
        return;
      }
      final o = await routes(widget.from, d, widget.reps);
      final s = await sp;
      final l = List<String>.from(s.getStringList('recents') ?? [])..remove(widget.dest);
      l.insert(0, widget.dest);
      await s.setStringList('recents', l.take(6).toList());
      if (mounted) {
        setState(() {
          to = d;
          opts = o;
        });
      }
    } catch (_) {
      if (mounted) setState(() => err = 'Connexion impossible. Vérifiez internet.');
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (err != null) {
      body = Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(err!)));
    } else if (opts == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final o = opts!;
      body = Column(children: [
        Expanded(
            child: trafficMap(widget.from, markers: [
          pin(widget.from, Icons.my_location, Colors.blue),
          pin(to!, Icons.flag, navy),
          ...widget.reps.map((r) => pin(r.p, Icons.warning_rounded, sevColor(r.sev))),
        ], lines: [
          for (var i = 0; i < o.length; i++)
            if (i != sel) Polyline(points: o[i].pts, color: Colors.grey, strokeWidth: 4),
          Polyline(points: o[sel].pts, color: Colors.blue, strokeWidth: 7),
        ])),
        sheet([
          for (var i = 0; i < o.length; i++)
            jam(
                i == 0 ? grn : (o[i].pen > 0 ? red : org),
                i == 0 ? 'Recommandé' : 'Alternative $i',
                '${o[i].km.toStringAsFixed(1)} km, ${o[i].pen > 0 ? '+${o[i].pen} min de bouchons signalés' : 'aucun bouchon signalé'}',
                '${o[i].total.round()} min',
                tap: () => setState(() => sel = i),
                sel: sel == i),
          const SizedBox(height: 8),
          bigButton('Naviguer avec Google Maps', () {
            final f = widget.from, t = to!;
            launchUrl(
                Uri.parse('https://www.google.com/maps/dir/?api=1&origin=${f.latitude},${f.longitude}&destination=${t.latitude},${t.longitude}&travelmode=driving'),
                mode: LaunchMode.externalApplication);
          }, dark: true),
        ]),
      ]);
    }
    return Scaffold(appBar: AppBar(title: Text('Vers ${widget.dest}')), body: body);
  }
}
