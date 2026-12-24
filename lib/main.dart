import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'config.dart';

const navy = Color(0xFF14213D), yel = Color(0xFFFFC627);
const grn = Color(0xFF1B7F4B), org = Color(0xFFA85400), red = Color(0xFFC62828);
final center = LatLng(5, 20);
const dm = Distance();
double meters(LatLng a, LatLng b) => dm.as(LengthUnit.Meter, a, b);
Future<SharedPreferences> get sp => SharedPreferences.getInstance();

class Rep {
  final LatLng p;
  final String type, sev, by;
  final DateTime t;
  Rep(this.p, this.type, this.sev, this.t, [this.by = '']);
}

class Place {
  final String name;
  final LatLng p;
  Place(this.name, this.p);
}

class Step {
  final LatLng p;
  final String text;
  final double dist;
  Step(this.p, this.text, this.dist);
}

class Opt {
  final List<LatLng> pts;
  final List<Step> steps;
  final double min, km;
  final int pen;
  Opt(this.pts, this.steps, this.min, this.km, this.pen);
  double get total => min + pen;
}

class Cl {
  final LatLng c;
  final int n;
  final String sev;
  Cl(this.c, this.n, this.sev);
  bool get hot => n >= 3;
  int get pen => math.min(60, (sev == 'Bloqué' ? 25 : (sev == 'Lent' ? 12 : 5)) + 5 * (n - 1));
}

int sevRank(String s) => s == 'Bloqué' ? 2 : (s == 'Lent' ? 1 : 0);
Color sevColor(String s) => s == 'Bloqué' ? red : (s == 'Lent' ? org : grn);

List<Cl> clusters(List<Rep> reps) {
  final used = <int>{};
  final out = <Cl>[];
  for (var i = 0; i < reps.length; i++) {
    if (used.contains(i)) continue;
    final g = <int>[for (var j = 0; j < reps.length; j++) if (!used.contains(j) && meters(reps[i].p, reps[j].p) < 300) j];
    used.addAll(g);
    var la = 0.0, ln = 0.0;
    var worst = 'Léger';
    for (final j in g) {
      la += reps[j].p.latitude;
      ln += reps[j].p.longitude;
      if (sevRank(reps[j].sev) > sevRank(worst)) worst = reps[j].sev;
    }
    out.add(Cl(LatLng(la / g.length, ln / g.length), g.length, worst));
  }
  return out;
}

final localReps = <Rep>[];
String get fsBase => 'https://firestore.googleapis.com/v1/projects/$firestoreProjectId/databases/(default)/documents';
String cellOf(LatLng p) => '${p.latitude.floor()}_${p.longitude.floor()}';

Future<LatLng?> locate() async {
  try {
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return null;
    final x = await Geolocator.getCurrentPosition();
    return LatLng(x.latitude, x.longitude);
  } catch (_) {
    return null;
  }
}

Future<List<Rep>> loadReports(List<LatLng> around) async {
  final cut = DateTime.now().subtract(const Duration(hours: 2));
  if (firestoreProjectId.isEmpty) return localReps.where((r) => r.t.isAfter(cut)).toList();
  final cells = <String>{
    for (final p in around) for (var dy = -1; dy <= 1; dy++) for (var dx = -1; dx <= 1; dx++) '${p.latitude.floor() + dy}_${p.longitude.floor() + dx}'
  }.take(30).toList();
  try {
    final r = await http.post(Uri.parse('$fsBase:runQuery?key=$firebaseApiKey'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'structuredQuery': {
            'from': [{'collectionId': 'reports'}],
            'where': {'fieldFilter': {'field': {'fieldPath': 'cell'}, 'op': 'IN', 'value': {'arrayValue': {'values': [for (final c in cells) {'stringValue': c}]}}}},
            'limit': 400
          }
        }));
    final out = <Rep>[];
    for (final e in jsonDecode(r.body) as List) {
      final f = e['document']?['fields'];
      if (f == null) continue;
      final t = DateTime.parse(f['t']['stringValue']);
      if (t.isBefore(cut)) continue;
      out.add(Rep(LatLng((f['lat']['doubleValue'] as num).toDouble(), (f['lng']['doubleValue'] as num).toDouble()), f['type']['stringValue'], f['sev']['stringValue'], t, f['by']?['stringValue'] ?? ''));
    }
    return out;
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
    final res = await http.post(Uri.parse('$fsBase/reports?key=$firebaseApiKey'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'fields': {
            'lat': {'doubleValue': r.p.latitude},
            'lng': {'doubleValue': r.p.longitude},
            'cell': {'stringValue': cellOf(r.p)},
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

Future<List<Place>> search(String q, LatLng bias) async {
  final u = Uri.https('photon.komoot.io', '/api/', {'q': q, 'limit': '6', 'lang': 'fr', 'lat': '${bias.latitude}', 'lon': '${bias.longitude}'});
  final j = jsonDecode((await http.get(u)).body);
  return [
    for (final f in j['features'])
      Place(
          [f['properties']['name'], f['properties']['street'], f['properties']['city'], f['properties']['country']].where((x) => x != null && x.toString().isNotEmpty).toSet().join(', '),
          LatLng((f['geometry']['coordinates'][1] as num).toDouble(), (f['geometry']['coordinates'][0] as num).toDouble()))
  ];
}

Future<String> country(LatLng p) async {
  try {
    final u = Uri.https('photon.komoot.io', '/reverse', {'lat': '${p.latitude}', 'lon': '${p.longitude}'});
    final j = jsonDecode((await http.get(u)).body);
    return (j['features'][0]['properties']['countrycode'] ?? '').toString().toUpperCase();
  } catch (_) {
    return '';
  }
}

String instr(dynamic s) {
  final m = s['maneuver'];
  final t = m['type'] as String, md = (m['modifier'] ?? '') as String, n = (s['name'] ?? '') as String;
  final on = n.isEmpty ? '' : ' sur $n';
  const dirs = {'left': 'à gauche', 'right': 'à droite', 'slight left': 'légèrement à gauche', 'slight right': 'légèrement à droite', 'sharp left': 'franchement à gauche', 'sharp right': 'franchement à droite'};
  if (t == 'depart') return 'Démarrez$on';
  if (t == 'arrive') return 'Vous êtes arrivé';
  if (t == 'roundabout' || t == 'rotary') return 'Prenez le rond-point$on';
  if (md == 'uturn') return 'Faites demi-tour$on';
  if (md == 'straight' || t == 'continue' || t == 'new name' || !dirs.containsKey(md)) return 'Continuez tout droit$on';
  return 'Tournez ${dirs[md]}$on';
}

Future<List<Opt>> routes(LatLng a, LatLng b, List<Rep> reps) async {
  final u = 'https://router.project-osrm.org/route/v1/driving/${a.longitude},${a.latitude};${b.longitude},${b.latitude}?alternatives=3&overview=full&geometries=geojson&steps=true';
  final j = jsonDecode((await http.get(Uri.parse(u))).body);
  final cls = clusters(reps);
  final out = <Opt>[];
  for (final r in j['routes']) {
    final pts = (r['geometry']['coordinates'] as List).map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())).toList();
    final steps = [
      for (final s in r['legs'][0]['steps']) Step(LatLng((s['maneuver']['location'][1] as num).toDouble(), (s['maneuver']['location'][0] as num).toDouble()), instr(s), (s['distance'] as num).toDouble())
    ];
    var pen = 0;
    for (final c in cls) {
      if (pts.any((p) => meters(p, c.c) < 200)) pen += c.pen;
    }
    out.add(Opt(pts, steps, (r['duration'] as num) / 60, (r['distance'] as num) / 1000, pen));
  }
  out.sort((x, y) => x.total.compareTo(y.total));
  return out;
}

const motoCc = {'CD', 'NG', 'UG', 'KE', 'TZ', 'RW', 'BJ', 'TG', 'CM', 'GH', 'CI', 'SN', 'ML', 'BF', 'NE', 'TD', 'CG', 'GA', 'BI', 'ET', 'MG', 'VN', 'TH', 'KH', 'ID', 'IN', 'PK', 'BD', 'NP', 'LK', 'PH', 'CO', 'MM', 'LA'};
const metroCc = {'FR', 'GB', 'JP', 'DE', 'US', 'CN', 'ES', 'IT', 'RU', 'EG', 'KR', 'MX', 'BR', 'CA', 'AT', 'BE', 'NL', 'CH', 'TR', 'AE', 'SG', 'HK', 'TW', 'AR', 'CL', 'PL', 'SE', 'DZ', 'IN'};
const collectiveCc = {'CD', 'CG', 'NG', 'GH', 'CM', 'SN', 'CI', 'KE', 'UG', 'TZ', 'ZM', 'ZW', 'ML', 'BF', 'GA', 'HT'};

class Mode {
  final String name, note;
  final int min;
  Mode(this.name, this.min, this.note);
}

List<Mode> modes(String cc, Opt o) {
  final tot = o.total, base = o.min, km = o.km;
  final l = <Mode>[];
  if (collectiveCc.contains(cc)) l.add(Mode('Taxi ou bus', (tot * 1.15).round(), 'Économique, mais pris dans les bouchons'));
  l.add(Mode('Voiture', tot.round(), 'Subit tout le trafic signalé'));
  if (motoCc.contains(cc) && km <= 40) l.add(Mode('Moto-taxi', (base * 0.65 + (tot - base) * 0.4).round(), 'Passe entre les files. Casque conseillé'));
  if (metroCc.contains(cc) && km >= 2) l.add(Mode('Métro ou train', (base * 0.8 + 10).round(), 'Évite la route. Vérifiez les horaires'));
  if (km <= 3) l.add(Mode('À pied', (km * 12).round(), 'Aucun bouchon'));
  l.sort((a, b) => a.min.compareTo(b.min));
  return l;
}

void main() => runApp(const NzelaApp());

class NzelaApp extends StatelessWidget {
  const NzelaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Nzela',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(useMaterial3: true, colorScheme: ColorScheme.fromSeed(seedColor: navy, primary: navy)),
        home: const Splash(),
      );
}

Widget trafficMap(LatLng c, {MapController? mc, double zoom = 14, List<Marker> markers = const [], List<Polyline> lines = const [], List<CircleMarker> circles = const []}) => FlutterMap(
      mapController: mc,
      options: MapOptions(initialCenter: c, initialZoom: zoom),
      children: [
        TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.nzela.app'),
        CircleLayer(circles: circles),
        PolylineLayer(polylines: lines),
        MarkerLayer(markers: markers),
      ],
    );

Marker pin(LatLng p, IconData i, Color c) => Marker(point: p, width: 32, height: 32, child: Icon(i, color: c, size: 30));
List<CircleMarker> hotCircles(List<Rep> r) => [for (final c in clusters(r)) if (c.hot) CircleMarker(point: c.c, radius: 200, useRadiusInMeter: true, color: const Color(0x4DC62828), borderColor: red, borderStrokeWidth: 2)];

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
      style: FilledButton.styleFrom(backgroundColor: dark ? navy : yel, foregroundColor: dark ? Colors.white : navy, minimumSize: const Size.fromHeight(56), textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
      onPressed: f,
      child: Text(t),
    );

Widget sheet(List<Widget> kids) => Builder(
    builder: (c) => Container(
          padding: const EdgeInsets.all(20),
          constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.6),
          decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: kids)),
        ));

Widget redBanner(String t) => Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: red, borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 32),
        const SizedBox(width: 12),
        Expanded(child: Text(t, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16))),
      ]),
    );

String hotText(LatLng from, Cl c) => 'ALERTE ROUGE : ${c.n} personnes signalent un gros embouteillage à ${(meters(from, c.c) / 1000).toStringAsFixed(1)} km';
List<Cl> hotsNear(LatLng h, List<Rep> r, double maxM) => (clusters(r).where((c) => c.hot && meters(h, c.c) < maxM).toList()..sort((a, b) => meters(h, a.c).compareTo(meters(h, b.c))));
Future<T?> go<T>(BuildContext c, Widget w) => Navigator.push<T>(c, MaterialPageRoute(builder: (_) => w));
List<Rep> nearest(LatLng h, List<Rep> r) => [...r]..sort((a, b) => meters(h, a.p).compareTo(meters(h, b.p)));

Widget repTile(LatLng h, Rep r) {
  final km = meters(h, r.p) / 1000;
  final m = DateTime.now().difference(r.t).inMinutes;
  return jam(sevColor(r.sev), r.type, 'à ${km.toStringAsFixed(1)} km, ${r.sev}${r.by.isEmpty ? '' : ', par ${r.by}'}', 'il y a $m min');
}

int _searchId = 0;

class PlaceField extends StatelessWidget {
  final LatLng bias;
  final String hint;
  final void Function(Place) onPick;
  const PlaceField({super.key, required this.bias, required this.hint, required this.onPick});
  @override
  Widget build(BuildContext context) => Autocomplete<Place>(
        displayStringForOption: (p) => p.name,
        optionsBuilder: (v) async {
          final q = v.text.trim();
          if (q.length < 3) return const <Place>[];
          final id = ++_searchId;
          await Future.delayed(const Duration(milliseconds: 450));
          if (id != _searchId) return const <Place>[];
          try {
            return await search(q, bias);
          } catch (_) {
            return const <Place>[];
          }
        },
        fieldViewBuilder: (ctx, c, f, _) => TextField(
          controller: c,
          focusNode: f,
          decoration: InputDecoration(hintText: hint, filled: true, fillColor: Colors.white, prefixIcon: const Icon(Icons.search), border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
        ),
        onSelected: onPick,
      );
}

class Splash extends StatefulWidget {
  const Splash({super.key});
  @override
  State<Splash> createState() => _SplashState();
}

class _SplashState extends State<Splash> {
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 2800), () {
      if (!mounted) return;
      Navigator.pushReplacement(
          context,
          PageRouteBuilder(
              transitionDuration: const Duration(milliseconds: 500),
              pageBuilder: (_, __, ___) => const Shell(),
              transitionsBuilder: (_, a, __, c) => FadeTransition(opacity: a, child: c)));
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: yel,
        body: Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 1000),
            curve: Curves.easeOut,
            builder: (_, v, child) => Opacity(opacity: v, child: Transform.scale(scale: 0.8 + 0.2 * v, child: child)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ClipRRect(borderRadius: BorderRadius.circular(48), child: Image.asset('assets/icon.png', width: 220, height: 220)),
              const SizedBox(height: 28),
              const Text('Nzela', style: TextStyle(fontSize: 44, fontWeight: FontWeight.w800, color: navy)),
              const SizedBox(height: 6),
              const Text('La route avant de partir.', style: TextStyle(fontSize: 18, color: navy)),
            ]),
          ),
        ),
      );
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
  }

  Future<void> relocate() async {
    final p = await locate();
    if (!mounted) return;
    setState(() => pos = p);
    if (p != null) {
      try {
        mc.move(p, 15);
      } catch (_) {}
    }
    await refresh();
  }

  Future<void> refresh() async {
    if (pos == null) return;
    final r = await loadReports([pos!]);
    if (mounted) setState(() => reps = r);
  }

  LatLng get here => pos ?? center;

  void msg(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> report() async {
    if (pos == null) return msg('Activez la localisation pour signaler un bouchon.');
    final ok = await go<bool>(context, ReportScreen(pos!, pseudo));
    if (ok == true) refresh();
  }

  Future<void> route(Place p) async {
    if (pos == null) return msg('Activez la localisation pour calculer un itinéraire.');
    await go(context, RouteScreen(p, pos!, reps));
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      MapTab(here: here, located: pos != null, reps: reps, mc: mc, onLocate: relocate, onRefresh: refresh, onReport: report, onRoute: route),
      RouteTab(here: here, onRoute: route),
      AlertsTab(here: here, reps: reps, onRefresh: refresh, onReport: report, onRoute: route),
      ProfileTab(pseudo: pseudo, onSave: (v) async {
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
  final bool located;
  final List<Rep> reps;
  final MapController mc;
  final VoidCallback onLocate, onRefresh, onReport;
  final Future<void> Function(Place) onRoute;
  const MapTab({super.key, required this.here, required this.located, required this.reps, required this.mc, required this.onLocate, required this.onRefresh, required this.onReport, required this.onRoute});

  @override
  Widget build(BuildContext context) {
    final near = nearest(here, reps);
    final hots = located ? hotsNear(here, reps, 10000) : <Cl>[];
    return Stack(children: [
      trafficMap(here, mc: mc, zoom: located ? 14 : 3, circles: hotCircles(reps), markers: [
        if (located) pin(here, Icons.my_location, Colors.blue),
        ...reps.map((r) => pin(r.p, Icons.warning_rounded, sevColor(r.sev))),
      ]),
      SafeArea(
          child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          PlaceField(bias: here, hint: 'Où allez-vous ?', onPick: onRoute),
          const SizedBox(height: 8),
          if (hots.isNotEmpty) redBanner(hotText(here, hots.first)),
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
            if (!located) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('Activez la localisation du téléphone, puis touchez le bouton de position.')),
            if (located && near.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('Aucun signalement récent autour de vous. Soyez le premier à en faire un.')),
            ...near.take(2).map((r) => repTile(here, r)),
            const SizedBox(height: 8),
            bigButton('Signaler un bouchon', onReport),
          ])),
    ]);
  }
}

class RouteTab extends StatefulWidget {
  final LatLng here;
  final Future<void> Function(Place) onRoute;
  const RouteTab({super.key, required this.here, required this.onRoute});
  @override
  State<RouteTab> createState() => _RouteTabState();
}

class _RouteTabState extends State<RouteTab> {
  List<Place> recents = [];
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final out = <Place>[];
    for (final s in (await sp).getStringList('recents') ?? <String>[]) {
      final a = s.split('|');
      if (a.length == 3) out.add(Place(a[0], LatLng(double.parse(a[1]), double.parse(a[2]))));
    }
    if (mounted) setState(() => recents = out);
  }

  Future<void> open(Place p) async {
    await widget.onRoute(p);
    load();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Où allez-vous ?', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
            const Text('Tapez un lieu dans n’importe quel pays. Nzela choisit l’itinéraire en tenant compte des alertes.'),
            const SizedBox(height: 16),
            Material(elevation: 2, borderRadius: BorderRadius.circular(16), child: PlaceField(bias: widget.here, hint: 'Quartier, avenue, ville, lieu', onPick: open)),
            if (recents.isNotEmpty) ...[
              const SizedBox(height: 24),
              const Text('Récents', style: TextStyle(fontWeight: FontWeight.bold)),
              Expanded(child: ListView(children: recents.map((r) => ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.history), title: Text(r.name), onTap: () => open(r))).toList())),
            ],
          ]),
        ),
      );
}

class AlertsTab extends StatefulWidget {
  final LatLng here;
  final List<Rep> reps;
  final Future<void> Function() onRefresh;
  final VoidCallback onReport;
  final Future<void> Function(Place) onRoute;
  const AlertsTab({super.key, required this.here, required this.reps, required this.onRefresh, required this.onReport, required this.onRoute});
  @override
  State<AlertsTab> createState() => _AlertsTabState();
}

class _AlertsTabState extends State<AlertsTab> {
  Place? sel;
  List<Rep>? placeReps;

  Future<void> pick(Place p) async {
    setState(() {
      sel = p;
      placeReps = null;
    });
    final r = await loadReports([p.p]);
    if (mounted) setState(() => placeReps = r.where((x) => meters(p.p, x.p) < 1500).toList());
  }

  @override
  Widget build(BuildContext context) {
    final s = sel;
    final List<Rep> l = s == null ? ([...widget.reps]..sort((a, b) => b.t.compareTo(a.t))) : (placeReps ?? []);
    final ref = s?.p ?? widget.here;
    final hots = hotsNear(ref, l, 2000);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Alertes', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Material(elevation: 2, borderRadius: BorderRadius.circular(16), child: PlaceField(bias: widget.here, hint: 'Voir les alertes d’un lieu', onPick: pick)),
          const SizedBox(height: 12),
          if (s != null) Row(children: [
            Expanded(child: Text(s.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
            TextButton(onPressed: () => setState(() => sel = null), child: const Text('Autour de moi')),
          ]),
          ...hots.map((c) => redBanner(hotText(ref, c))),
          Expanded(
              child: RefreshIndicator(
                  onRefresh: widget.onRefresh,
                  child: ListView(children: [
                    if (s != null && placeReps == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
                    if (l.isEmpty && (s == null || placeReps != null)) const Padding(padding: EdgeInsets.all(16), child: Text('Aucune alerte dans les 2 dernières heures.')),
                    ...l.map((r) => repTile(ref, r)),
                  ]))),
          if (s != null) Padding(padding: const EdgeInsets.only(top: 8), child: bigButton('Itinéraire vers ce lieu', () => widget.onRoute(s), dark: true)),
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: bigButton('Signaler un bouchon', widget.onReport)),
        ]),
      ),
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
          const SizedBox(height: 12),
          const Text('Votre pseudo apparaît sur vos signalements.'),
          const SizedBox(height: 16),
          ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.info_outline), title: const Text('À propos de l’application'), trailing: const Icon(Icons.chevron_right), onTap: () => go(context, const AboutScreen())),
        ]),
      );
}

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});
  static const skills = ['Stratège en Solution Digitale', 'Data Scientist', 'Développeur'];
  static const help = [
    'Voir les bouchons autour de vous, signalés par les autres usagers.',
    'Être alerté en rouge quand plusieurs personnes signalent le même endroit.',
    'Vérifier un lieu avant de partir : tapez son nom et consultez ses alertes.',
    'Obtenir le meilleur itinéraire, calculé en tenant compte des alertes de chaque trajet.',
    'Choisir le moyen le plus rapide selon votre pays : taxi, bus, moto, métro ou marche.',
    'Être guidé dans l’application, sans la quitter.',
    'Signaler un bouchon, un accident ou une route inondée en quelques secondes.',
  ];
  Widget bullet(IconData i, Color c, String t) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(i, color: c, size: 20), const SizedBox(width: 10), Expanded(child: Text(t, style: const TextStyle(fontSize: 15)))]));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('À propos')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          Center(child: ClipRRect(borderRadius: BorderRadius.circular(44), child: Image.asset('assets/icon.png', width: 220, height: 220))),
          const SizedBox(height: 16),
          const Center(child: Text('Nzela', style: TextStyle(fontSize: 36, fontWeight: FontWeight.w800))),
          const Center(child: Text('La route avant de partir.', style: TextStyle(fontSize: 16))),
          const SizedBox(height: 28),
          const Text('Pourquoi Nzela ?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          const Text(
              'Nzela (« route » en lingala) est une application communautaire qui vous aide à éviter les embouteillages, avant de partir et pendant le trajet.\n\n'
              'Les embouteillages font perdre des heures chaque semaine, du carburant et beaucoup de patience. Avec Nzela, ce sont les usagers eux-mêmes qui vous disent où ça bloque, et l’application en tire le meilleur chemin pour vous.',
              style: TextStyle(fontSize: 15, height: 1.4)),
          const SizedBox(height: 16),
          const Text('Comment elle vous aide', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          ...help.map((t) => bullet(Icons.check_circle, grn, t)),
          const SizedBox(height: 6),
          const Text('Plus il y a d’usagers qui signalent, plus Nzela est précise. Elle fonctionne partout dans le monde.', style: TextStyle(fontSize: 15, height: 1.4)),
          const SizedBox(height: 28),
          const Divider(),
          const SizedBox(height: 24),
          const Center(child: CircleAvatar(radius: 56, backgroundImage: AssetImage('assets/md_david.jpg'))),
          const SizedBox(height: 14),
          const Center(child: Text('Application créée par', style: TextStyle(fontSize: 14))),
          const Center(child: Text('MD David', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800))),
          const SizedBox(height: 24),
          const Text('Compétences', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          ...skills.map((t) => bullet(Icons.star, navy, t)),
          const SizedBox(height: 20),
          const Center(child: Text('Version 1.4.0\nCartes : OpenStreetMap. Itinéraires : OSRM. Lieux : Photon.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12))),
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
  Widget chips(List<String> l, String cur, void Function(String) f) => Wrap(spacing: 8, runSpacing: 8, children: l.map((t) => ChoiceChip(label: Text(t), selected: cur == t, onSelected: (_) => f(t))).toList());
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
  final Place dest;
  final LatLng from;
  final List<Rep> reps;
  const RouteScreen(this.dest, this.from, this.reps, {super.key});
  @override
  State<RouteScreen> createState() => _RouteState();
}

class _RouteState extends State<RouteScreen> {
  List<Opt>? opts;
  List<Rep> all = [];
  String cc = '';
  String? err;
  int sel = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final d = widget.dest;
      final seen = <String>{};
      all = [...widget.reps, ...await loadReports([d.p])].where((r) => seen.add('${r.p.latitude},${r.p.longitude},${r.t}')).toList();
      final o = await routes(widget.from, d.p, all);
      final c = await country(widget.from);
      final s = await sp;
      final l = List<String>.from(s.getStringList('recents') ?? [])..removeWhere((x) => x.startsWith('${d.name}|'));
      l.insert(0, '${d.name}|${d.p.latitude}|${d.p.longitude}');
      await s.setStringList('recents', l.take(6).toList());
      if (mounted) {
        setState(() {
          opts = o;
          cc = c;
        });
      }
    } catch (_) {
      if (mounted) setState(() => err = 'Itinéraire impossible (distance trop grande, mer, ou pas de connexion).');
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
      final ms = modes(cc, o[sel]);
      body = Column(children: [
        Expanded(
            child: trafficMap(widget.from, circles: hotCircles(all), markers: [
          pin(widget.from, Icons.my_location, Colors.blue),
          pin(widget.dest.p, Icons.flag, navy),
          ...all.map((r) => pin(r.p, Icons.warning_rounded, sevColor(r.sev))),
        ], lines: [
          for (var i = 0; i < o.length; i++) if (i != sel) Polyline(points: o[i].pts, color: Colors.grey, strokeWidth: 4),
          Polyline(points: o[sel].pts, color: Colors.blue, strokeWidth: 7),
        ])),
        sheet([
          for (var i = 0; i < o.length; i++)
            jam(i == 0 ? grn : (o[i].pen > 0 ? red : org), i == 0 ? 'Recommandé' : 'Alternative $i',
                '${o[i].km.toStringAsFixed(1)} km, ${o[i].pen > 0 ? '+${o[i].pen} min d’alertes sur le trajet' : 'aucune alerte sur le trajet'}', '${o[i].total.round()} min',
                tap: () => setState(() => sel = i), sel: sel == i),
          const SizedBox(height: 8),
          const Text('Moyen le plus rapide (estimation)', style: TextStyle(fontWeight: FontWeight.bold)),
          for (var i = 0; i < ms.length && i < 3; i++) jam(i == 0 ? grn : org, ms[i].name, ms[i].note, '${ms[i].min} min'),
          const SizedBox(height: 8),
          bigButton('Démarrer la navigation', () => go(context, NavScreen(o[sel], widget.dest)), dark: true),
        ]),
      ]);
    }
    return Scaffold(appBar: AppBar(title: Text('Vers ${widget.dest.name}', overflow: TextOverflow.ellipsis)), body: body);
  }
}

class NavScreen extends StatefulWidget {
  final Opt o;
  final Place dest;
  const NavScreen(this.o, this.dest, {super.key});
  @override
  State<NavScreen> createState() => _NavState();
}

class _NavState extends State<NavScreen> {
  final mc = MapController();
  StreamSubscription<Position>? sub;
  LatLng? me;
  int i = 0;
  bool done = false;

  @override
  void initState() {
    super.initState();
    sub = Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 10)).listen(onPos, onError: (_) {});
  }

  void onPos(Position p) {
    final q = LatLng(p.latitude, p.longitude);
    final st = widget.o.steps;
    var k = i;
    while (k < st.length - 1 && meters(q, st[k + 1].p) < 35) {
      k++;
    }
    setState(() {
      me = q;
      i = k;
      done = meters(q, widget.dest.p) < 40;
    });
    try {
      mc.move(q, 17);
    } catch (_) {}
  }

  @override
  void dispose() {
    sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.o, st = o.steps;
    final start = me ?? o.pts.first;
    final nx = i + 1 < st.length ? st[i + 1] : null;
    final rest = st.skip(i + 1).fold<double>(0, (a, s) => a + s.dist) + (nx == null || me == null ? 0 : meters(me!, nx.p));
    final text = done || nx == null ? 'Vous êtes arrivé' : 'Dans ${meters(start, nx.p).round()} m : ${nx.text}';
    return Scaffold(
      body: Stack(children: [
        trafficMap(start, mc: mc, zoom: 16, markers: [pin(start, Icons.navigation, Colors.blue), pin(widget.dest.p, Icons.flag, navy)], lines: [Polyline(points: o.pts, color: Colors.blue, strokeWidth: 7)]),
        SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(color: done ? grn : navy, borderRadius: BorderRadius.circular(16)),
                    child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800))))),
        Align(
            alignment: Alignment.bottomCenter,
            child: sheet([
              Text('Reste ${(rest / 1000).toStringAsFixed(1)} km, environ ${(rest / 1000 * o.total / o.km).round()} min', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              bigButton(done ? 'Terminer' : 'Arrêter la navigation', () => Navigator.pop(context), dark: true),
            ])),
      ]),
    );
  }
}
