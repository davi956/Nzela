import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'config.dart';

const navy = Color(0xFF14213D), yel = Color(0xFFFFC627);
const grn = Color(0xFF1B7F4B), org = Color(0xFFA85400), red = Color(0xFFC62828);
final center = LatLng(-4.3217, 15.3125);
const dm = Distance();

class Rep {
  final LatLng p;
  final String type, sev;
  final DateTime t;
  Rep(this.p, this.type, this.sev, this.t);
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
              DateTime.parse(f['t']['stringValue']));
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

void main() => runApp(const NzelaApp());

class NzelaApp extends StatelessWidget {
  const NzelaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Nzela',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: navy, primary: navy)),
        home: const Home(),
      );
}

Widget trafficMap(LatLng c,
        {List<Marker> markers = const [], List<Polyline> lines = const []}) =>
    FlutterMap(
      key: ValueKey(c),
      options: MapOptions(initialCenter: c, initialZoom: 14),
      children: [
        TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.nzela.app'),
        PolylineLayer(polylines: lines),
        MarkerLayer(markers: markers),
      ],
    );

Marker pin(LatLng p, IconData i, Color c) =>
    Marker(point: p, width: 32, height: 32, child: Icon(i, color: c, size: 30));

Widget jam(Color c, String a, String b, String t,
        {VoidCallback? tap, bool sel = false}) =>
    ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      tileColor: sel ? const Color(0xFFEAF0FA) : null,
      onTap: tap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: Container(
          width: 8,
          height: 40,
          decoration:
              BoxDecoration(color: c, borderRadius: BorderRadius.circular(4))),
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
      decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: kids),
    );

Future<T?> go<T>(BuildContext c, Widget w) =>
    Navigator.push<T>(c, MaterialPageRoute(builder: (_) => w));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  LatLng? pos;
  List<Rep> reps = [];

  @override
  void initState() {
    super.initState();
    init();
  }

  Future<void> init() async {
    final p = await locate();
    if (mounted) setState(() => pos = p);
    await refresh();
  }

  Future<void> refresh() async {
    final r = await loadReports();
    if (mounted) setState(() => reps = r);
  }

  @override
  Widget build(BuildContext context) {
    final here = pos ?? center;
    final near = [...reps]
      ..sort((a, b) => dm.as(LengthUnit.Meter, here, a.p)
          .compareTo(dm.as(LengthUnit.Meter, here, b.p)));
    return Scaffold(
      body: Stack(children: [
        trafficMap(here, markers: [
          pin(here, Icons.my_location, Colors.blue),
          ...reps.map((r) => pin(r.p, Icons.warning_rounded, sevColor(r.sev))),
        ]),
        SafeArea(
            child: Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            decoration: InputDecoration(
              hintText: 'Où allez-vous ?',
              filled: true,
              fillColor: Colors.white,
              prefixIcon: const Icon(Icons.search),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none),
            ),
            onSubmitted: (v) => go(context, RouteScreen(v, here, reps)),
          ),
        )),
        Align(
            alignment: Alignment.bottomCenter,
            child: sheet([
              const Text('Bouchons signalés près de vous',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              if (near.isEmpty)
                const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Aucun signalement récent. Soyez le premier à en faire un.')),
              ...near.take(3).map((r) {
                final km = dm.as(LengthUnit.Meter, here, r.p) / 1000;
                final m = DateTime.now().difference(r.t).inMinutes;
                return jam(sevColor(r.sev), r.type,
                    'à ${km.toStringAsFixed(1)} km, ${r.sev}', 'il y a $m min');
              }),
              const SizedBox(height: 8),
              bigButton('Signaler un bouchon', () async {
                final ok = await go<bool>(context, ReportScreen(here));
                if (ok == true) refresh();
              }),
            ])),
      ]),
    );
  }
}

class ReportScreen extends StatefulWidget {
  final LatLng pos;
  const ReportScreen(this.pos, {super.key});
  @override
  State<ReportScreen> createState() => _ReportState();
}

class _ReportState extends State<ReportScreen> {
  String type = 'Bouchon', sev = 'Lent';
  Widget chips(List<String> l, String cur, void Function(String) f) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: l
          .map((t) => ChoiceChip(
              label: Text(t), selected: cur == t, onSelected: (_) => f(t)))
          .toList());

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Que se passe-t-il ?')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            chips(
                ['Bouchon', 'Accident', 'Route inondée', 'Camion en panne', 'Travaux', 'Route fermée'],
                type,
                (t) => setState(() => type = t)),
            const SizedBox(height: 24),
            const Text('Gravité', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            chips(['Léger', 'Lent', 'Bloqué'], sev, (t) => setState(() => sev = t)),
            const Spacer(),
            bigButton('Envoyer le signalement', () async {
              final m = ScaffoldMessenger.of(context);
              final nav = Navigator.of(context);
              final ok = await sendReport(Rep(widget.pos, type, sev, DateTime.now().toUtc()));
              m.showSnackBar(SnackBar(
                  content: Text(ok ? 'Signalement envoyé : $type ($sev)' : 'Envoi impossible. Vérifiez internet.')));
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
      if (mounted) setState(() {
        to = d;
        opts = o;
      });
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
          bigButton('Démarrer', () {
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Guidage vocal : prochaine version')));
          }, dark: true),
        ]),
      ]);
    }
    return Scaffold(appBar: AppBar(title: Text('Vers ${widget.dest}')), body: body);
  }
}
