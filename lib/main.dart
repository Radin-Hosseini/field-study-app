import 'dart:async';
import 'dart:io';

import 'package:device_calendar/device_calendar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:polar/polar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:url_launcher/url_launcher.dart';

final FlutterLocalNotificationsPlugin _notifications =
    FlutterLocalNotificationsPlugin();

/// Globaler Schlüssel, damit wir auch von außerhalb der Bildschirme
/// (z.B. beim Antippen einer Benachrichtigung) navigieren können.
final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

/// Markierung, die wir der "Brustgurt anlegen"-Benachrichtigung mitgeben,
/// damit wir beim Antippen wissen, dass der Aufnahme-Bildschirm geöffnet werden soll.
const String _aufnahmePayload = 'aufnahme';

Future<void> _initNotifications() async {
  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  const iosInit = DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  );
  const initSettings = InitializationSettings(android: androidInit, iOS: iosInit);
  await _notifications.initialize(
    initSettings,
    onDidReceiveNotificationResponse: _onNotificationTap,
  );
}

/// Wird aufgerufen, wenn der Nutzer eine Benachrichtigung antippt,
/// während die App läuft oder im Hintergrund ist.
void _onNotificationTap(NotificationResponse response) {
  if (response.payload == _aufnahmePayload) {
    _oeffneAufnahmeBildschirm();
  }
}

/// Öffnet den Aufnahme-Bildschirm mit den gespeicherten IDs.
/// Sind keine gespeichert, passiert nichts (es bleibt das Setup sichtbar).
Future<void> _oeffneAufnahmeBildschirm() async {
  final prefs = await SharedPreferences.getInstance();
  final probandId = prefs.getString('probandId') ?? '';
  final deviceId = prefs.getString('deviceId') ?? '';
  if (probandId.isEmpty || deviceId.isEmpty) return;

  _navigatorKey.currentState?.push(
    MaterialPageRoute(
      builder: (context) => PolarScreen(
        probandId: probandId,
        deviceId: deviceId,
      ),
    ),
  );
}

Future<bool> _requestNotificationPermission() async {
  final iosImpl = _notifications
      .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
  if (iosImpl != null) {
    final granted = await iosImpl.requestPermissions(
      alert: true,
      badge: true,
      sound: true,
    );
    return granted ?? false;
  }
  final androidImpl = _notifications.resolvePlatformSpecificImplementation<
      AndroidFlutterLocalNotificationsPlugin>();
  if (androidImpl != null) {
    final granted = await androidImpl.requestNotificationsPermission();
    return granted ?? false;
  }
  return false;
}

/// Richtet den Android-Vordergrund-Dienst ein (nötig, damit die Aufnahme
/// auf Android auch bei gesperrtem Bildschirm weiterläuft). Auf iOS ohne Wirkung.
void _initForegroundTask() {
  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'aufnahme_service',
      channelName: 'Aufnahme läuft',
      channelDescription:
          'Zeigt an, dass die Herzraten-Aufnahme im Hintergrund läuft.',
      channelImportance: NotificationChannelImportance.LOW,
      priority: NotificationPriority.LOW,
    ),
    iosNotificationOptions: const IOSNotificationOptions(),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.nothing(),
      autoRunOnBoot: false,
      allowWakeLock: true,
      allowWifiLock: false,
    ),
  );
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  tz.initializeTimeZones();
  _initNotifications();
  _initForegroundTask();
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Beim Start einmal den Kalender scannen und Erinnerungen planen.
    _scanneKalenderUndPlane();
    // Falls die App durch Antippen einer Benachrichtigung geöffnet wurde
    // (während sie vorher ganz geschlossen war), direkt zum Aufnahme-Bildschirm.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final launchDetails =
          await _notifications.getNotificationAppLaunchDetails();
      if (launchDetails?.didNotificationLaunchApp == true &&
          launchDetails?.notificationResponse?.payload == _aufnahmePayload) {
        _oeffneAufnahmeBildschirm();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Jedes Mal, wenn die App wieder in den Vordergrund kommt, neu scannen.
    if (state == AppLifecycleState.resumed) {
      _scanneKalenderUndPlane();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Feldstudie - H10 Test',
      navigatorKey: _navigatorKey,
      home: const SetupScreen(),
    );
  }
}

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _probandIdController = TextEditingController();
  final _deviceIdController = TextEditingController();
  final _umfrageLinkController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ladeGespeicherteWerte();
  }

  Future<void> _ladeGespeicherteWerte() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _probandIdController.text = prefs.getString('probandId') ?? '';
      _deviceIdController.text = prefs.getString('deviceId') ?? '';
      _umfrageLinkController.text =
          prefs.getString(_umfrageLinkKey) ?? _umfrageLinkDefault;
    });
  }

  Future<void> _weiter() async {
    final probandId = _probandIdController.text.trim();
    final deviceId = _deviceIdController.text.trim();
    if (probandId.isEmpty || deviceId.isEmpty) return;

    // Eingaben dauerhaft speichern, damit sie beim nächsten Mal vorausgefüllt sind.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('probandId', probandId);
    await prefs.setString('deviceId', deviceId);
    await prefs.setString(_umfrageLinkKey, _umfrageLinkController.text.trim());

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => PolarScreen(
          probandId: probandId,
          deviceId: deviceId,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _probandIdController.dispose();
    _deviceIdController.dispose();
    _umfrageLinkController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Setup')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Karte 1: Deine Daten.
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Deine Daten',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _probandIdController,
                    decoration: const InputDecoration(
                      labelText: 'Proband-ID',
                      prefixIcon: Icon(Icons.person),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _deviceIdController,
                    decoration: const InputDecoration(
                      labelText: 'Brustgurt-ID',
                      prefixIcon: Icon(Icons.monitor_heart),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Karte 2: Fragebogen.
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Fragebogen',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _umfrageLinkController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Umfrage-Link (SoSci)',
                      helperText: 'Leer lassen = eingebauter NASA-TLX',
                      prefixIcon: Icon(Icons.link),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          FilledButton(
            onPressed: _weiter,
            child: const Text('Weiter'),
          ),
          const SizedBox(height: 24),

          OutlinedButton.icon(
            icon: const Icon(Icons.video_call),
            label: const Text('Meine Meetings'),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (context) => const MeetingsScreen()),
              );
            },
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.calendar_month),
            label: const Text('Kalender auswählen'),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => const KalenderAuswahlScreen(),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class PolarScreen extends StatefulWidget {
  const PolarScreen({super.key, required this.probandId, required this.deviceId});

  final String probandId;
  final String deviceId;

  @override
  State<PolarScreen> createState() => _PolarScreenState();
}

class _PolarScreenState extends State<PolarScreen> {
  final Polar _polar = Polar();
  StreamSubscription<PolarHrData>? _hrSubscription;
  StreamSubscription<PolarBatteryLevelEvent>? _batterySubscription;
  StreamSubscription<PolarDeviceDisconnectedEvent>? _disconnectSubscription;

  String _status = 'Bereit';
  int? _bpm;
  int? _lastRr;
  int? _akku;
  int _rrCount = 0;
  bool _connected = false;
  bool _recording = false;
  File? _sessionFile;
  DateTime? _sessionStart;
  DateTime? _sessionEnd;

  Future<void> _connect() async {
    setState(() => _status = 'Verbinde mit ${widget.deviceId} ...');

    // Akkustand mitverfolgen, damit man einen leeren Gurt vorher bemerkt.
    _batterySubscription ??= _polar.batteryLevel.listen((e) {
      if (e.identifier != widget.deviceId) return;
      setState(() => _akku = e.level);
    });

    // Verbindungsabbruch sofort melden — nicht erst nach 10 Minuten Stille.
    _disconnectSubscription ??= _polar.deviceDisconnected.listen((e) {
      if (e.info.deviceId != widget.deviceId) return;
      setState(() {
        _connected = false;
        _status = _recording ? 'Brustgurt getrennt!' : 'Nicht verbunden';
      });
      if (_recording) _meldeVerbindungWeg();
    });

    await _polar.connectToDevice(widget.deviceId);

    // Warten bis das Gerät bereit ist, Live-Daten zu streamen.
    await _polar.sdkFeatureReady.firstWhere(
      (e) => e.identifier == widget.deviceId && e.feature == PolarSdkFeature.onlineStreaming,
    );

    setState(() {
      _status = 'Verbunden';
      _connected = true;
    });

    _hrSubscription = _polar.startHrStreaming(widget.deviceId).listen((data) {
      final sample = data.samples.first;
      setState(() => _bpm = sample.hr);
      if (_recording) {
        for (final rr in sample.rrsMs) {
          _saveRr(rr);
        }
      }
    });
  }

  Future<void> _startSession() async {
    // Bei schwachem Akku lieber vorher warnen als mitten im Meeting ausfallen.
    final akku = _akku;
    if (akku != null && akku < _akkuWarnGrenze) {
      final weiter = await _frageTrotzSchwachemAkku(akku);
      if (!weiter) return;
    }

    final start = DateTime.now();
    _sessionFile = await _createSessionFile(start);

    // Auf Android den Vordergrund-Dienst starten, damit die Aufnahme
    // auch bei gesperrtem Bildschirm weiterläuft. (Auf iOS nicht nötig.)
    if (Platform.isAndroid) {
      await FlutterForegroundTask.startService(
        serviceId: 256,
        notificationTitle: 'Aufnahme läuft',
        notificationText: 'Herzrate wird aufgezeichnet.',
      );
    }

    setState(() {
      _sessionStart = start;
      _sessionEnd = null;
      _recording = true;
      _rrCount = 0;
      _status = 'Session läuft';
    });

    // Läuft gerade ein Kalender-Meeting? Dann nach dessen geplantem Ende
    // nachhaken, falls es länger dauert und das Stoppen vergessen wird.
    final meeting = await _aktuellesMeeting();
    final geplantesEnde = meeting?.end;
    if (geplantesEnde != null) {
      await _planeNachhaken(geplantesEnde, meeting?.title ?? 'Meeting');
    }
  }

  /// Fragt nach, ob mit schwachem Brustgurt-Akku wirklich gestartet werden soll.
  Future<bool> _frageTrotzSchwachemAkku(int akku) async {
    final antwort = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('⚠️ Brustgurt-Akku schwach'),
        content: Text(
          'Der Brustgurt hat nur noch $akku %. Wenn er während des Meetings '
          'ausgeht, fehlen die Daten.\n\nBatterie jetzt wechseln?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Trotzdem starten'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Abbrechen'),
          ),
        ],
      ),
    );
    return antwort ?? false;
  }

  Future<void> _stopSession() async {
    if (!_recording) return;

    final start = _sessionStart ?? DateTime.now();
    final stop = DateTime.now();

    setState(() {
      _sessionEnd = stop;
      _recording = false;
      _status = 'Session beendet';
    });

    await _hrSubscription?.cancel();
    _hrSubscription = null;
    await _polar.disconnectFromDevice(widget.deviceId);
    setState(() => _connected = false);

    // Aufnahme ist gestoppt -> nicht weiter nachfragen.
    await _raeumeNachhakenAb();

    // Vordergrund-Dienst auf Android wieder beenden.
    if (Platform.isAndroid) {
      await FlutterForegroundTask.stopService();
    }

    // Nachfragen, wann das Meeting wirklich zu Ende war — das geplante Ende
    // stimmt oft nicht, und beim Stoppen wird es leicht vergessen.
    final meetingEnde = await _frageMeetingEnde(stop);

    await _schreibeInfoDatei(
      start: start,
      stop: stop,
      meetingEnde: meetingEnde,
    );

    if (!mounted) return;

    // Online-Umfrage öffnen, falls hinterlegt. Sonst der eingebaute
    // NASA-TLX als Rückfall — so steht nie jemand ohne Fragebogen da.
    if (await _oeffneUmfrage(widget.probandId)) return;

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => NasaTlxScreen(
          probandId: widget.probandId,
          sessionTimestamp: _forFilename(start),
        ),
      ),
    );
  }

  /// Warnt sofort, wenn der Brustgurt während der Aufnahme abreißt —
  /// dann kann man die Batterie wechseln, statt es erst hinterher zu merken.
  Future<void> _meldeVerbindungWeg() async {
    await _notifications.show(
      _verbindungWegId,
      '⚠️ Brustgurt nicht mehr verbunden',
      'Die Aufnahme misst gerade nichts. Batterie prüfen oder Gurt richten.',
      _erinnerungDetails,
      payload: _aufnahmePayload,
    );
  }

  /// Fragt per Uhrzeit-Rädchen nach dem tatsächlichen Meeting-Ende.
  /// Vorausgefüllt mit dem Stopp-Zeitpunkt; Abbrechen behält diesen bei.
  Future<DateTime> _frageMeetingEnde(DateTime stop) async {
    if (!mounted) return stop;

    final gewaehlt = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(stop),
      helpText: 'Wann hat das Meeting tatsächlich geendet?',
      confirmText: 'Passt',
      cancelText: 'Abbrechen',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );

    if (gewaehlt == null) return stop;
    return DateTime(
      stop.year,
      stop.month,
      stop.day,
      gewaehlt.hour,
      gewaehlt.minute,
    );
  }

  /// Schreibt die Eckdaten der Session in eine eigene Info-Datei, damit die
  /// Messdatei mit den RR-Werten unverändert maschinenlesbar bleibt.
  Future<void> _schreibeInfoDatei({
    required DateTime start,
    required DateTime stop,
    required DateTime meetingEnde,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(
      '${dir.path}/session_${widget.probandId}_${_forFilename(start)}_info.csv',
    );
    final buffer = StringBuffer('feld,wert\n')
      ..writeln('proband_id,${widget.probandId}')
      ..writeln('session_start,${start.toIso8601String()}')
      ..writeln('session_stop,${stop.toIso8601String()}')
      ..writeln('meeting_ende,${meetingEnde.toIso8601String()}')
      ..writeln('meeting_ende_ms,${meetingEnde.millisecondsSinceEpoch}');
    await file.writeAsString(buffer.toString());
  }

  String _forFilename(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}_${two(dt.hour)}${two(dt.minute)}${two(dt.second)}';
  }

  Future<File> _createSessionFile(DateTime start) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/session_${widget.probandId}_${_forFilename(start)}.csv');
    await file.writeAsString('timestamp_ms,rr_ms\n');
    return file;
  }

  Future<void> _saveRr(int rrMs) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    await _sessionFile?.writeAsString(
      '$timestamp,$rrMs\n',
      mode: FileMode.append,
    );
    setState(() {
      _lastRr = rrMs;
      _rrCount++;
    });
  }

  @override
  void dispose() {
    _hrSubscription?.cancel();
    _batterySubscription?.cancel();
    _disconnectSubscription?.cancel();
    super.dispose();
  }

  String _formatTime(DateTime? dt) {
    if (dt == null) return '--';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  /// Eine Zeile "Beschriftung links, Wert rechts" für die Info-Karten.
  Widget _infoZeile(String label, String wert) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.grey)),
          Text(wert, style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final akku = _akku;
    final akkuSchwach = akku != null && akku < _akkuWarnGrenze;

    return Scaffold(
      appBar: AppBar(title: Text('Aufnahme - ${widget.probandId}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Verbindungs-Karte: Zustand, Status und Akku auf einen Blick.
          Card(
            child: ListTile(
              leading: Icon(
                Icons.circle,
                color: _connected ? Colors.green : Colors.red,
                size: 20,
              ),
              title: Text(
                _connected ? 'Verbunden' : 'Nicht verbunden',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text(_status),
              trailing: akku != null
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          akkuSchwach
                              ? Icons.battery_alert
                              : Icons.battery_full,
                          size: 20,
                          color: akkuSchwach ? Colors.red : Colors.grey,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$akku %',
                          style: TextStyle(
                            color: akkuSchwach ? Colors.red : Colors.grey,
                            fontWeight: akkuSchwach ? FontWeight.bold : null,
                          ),
                        ),
                      ],
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 24),

          // Herzfrequenz groß in der Mitte.
          Center(
            child: Column(
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.favorite, color: Colors.red, size: 32),
                    const SizedBox(width: 12),
                    Text(
                      _bpm != null ? '$_bpm' : '--',
                      style: const TextStyle(
                        fontSize: 56,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'BPM',
                      style: TextStyle(fontSize: 20, color: Colors.grey),
                    ),
                  ],
                ),
                Text(
                  'RR: ${_lastRr ?? '--'} ms',
                  style: const TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // Session-Karte: alles zur laufenden Aufnahme.
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                children: [
                  _infoZeile('Gespeicherte Werte', '$_rrCount'),
                  _infoZeile('Session-Start', _formatTime(_sessionStart)),
                  _infoZeile('Session-Ende', _formatTime(_sessionEnd)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          // Bedienung: ein Knopf pro Zeile, volle Breite.
          FilledButton(
            onPressed: _connected ? null : _connect,
            child: const Text('Verbinden'),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _connected && !_recording ? _startSession : null,
            child: const Text('Session starten'),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _recording ? () => _stopSession() : null,
            child: const Text('Session beenden'),
          ),
        ],
      ),
    );
  }
}

class _TlxFrage {
  const _TlxFrage(this.titel, this.beschreibung);

  final String titel;
  final String beschreibung;
}

const List<_TlxFrage> _tlxFragen = [
  _TlxFrage(
    'Geistige Anforderung',
    'Wie viel geistige Aktivität war nötig (Denken, Entscheiden, Rechnen, '
        'Erinnern, Schauen, Suchen)? War die Aufgabe leicht oder anspruchsvoll, '
        'einfach oder komplex?',
  ),
  _TlxFrage(
    'Körperliche Anforderung',
    'Wie viel körperliche Aktivität war nötig (Schieben, Ziehen, Drehen, '
        'Kontrollieren, Aktivieren)? War die Aufgabe leicht oder anstrengend, '
        'locker oder kräftezehrend?',
  ),
  _TlxFrage(
    'Zeitliche Anforderung',
    'Wie viel Zeitdruck gab es wegen der Geschwindigkeit, mit der Aufgaben '
        'abliefen? War das Tempo langsam und entspannt oder schnell und hektisch?',
  ),
  _TlxFrage(
    'Eigene Leistung',
    'Wie erfolgreich war man bei der Erfüllung der Aufgabe? Wie zufrieden war '
        'man mit der eigenen Leistung?',
  ),
  _TlxFrage(
    'Anstrengung',
    'Wie hart musste man arbeiten (geistig und körperlich), um sein '
        'Leistungsniveau zu erreichen?',
  ),
  _TlxFrage(
    'Frustration',
    'Wie unsicher, entmutigt, irritiert, gestresst oder genervt vs. sicher, '
        'zufrieden, entspannt fühlte man sich während der Aufgabe?',
  ),
];

class NasaTlxScreen extends StatefulWidget {
  const NasaTlxScreen({super.key, required this.probandId, required this.sessionTimestamp});

  final String probandId;
  final String sessionTimestamp;

  @override
  State<NasaTlxScreen> createState() => _NasaTlxScreenState();
}

class _NasaTlxScreenState extends State<NasaTlxScreen> {
  final List<double> _werte = List.filled(_tlxFragen.length, 50);

  Future<void> _speichern() async {
    final durchschnitt = _werte.reduce((a, b) => a + b) / _werte.length;

    final dir = await getApplicationDocumentsDirectory();
    final file = File(
      '${dir.path}/nasa_tlx_${widget.probandId}_${widget.sessionTimestamp}.csv',
    );

    final buffer = StringBuffer('dimension,wert\n');
    for (var i = 0; i < _tlxFragen.length; i++) {
      buffer.writeln('${_tlxFragen[i].titel},${_werte[i].round()}');
    }
    buffer.writeln('Durchschnitt (Raw TLX),${durchschnitt.toStringAsFixed(1)}');
    await file.writeAsString(buffer.toString());

    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Fragebogen (NASA-TLX)')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          for (var i = 0; i < _tlxFragen.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _tlxFragen[i].titel,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  Text(
                    _tlxFragen[i].beschreibung,
                    style: const TextStyle(fontSize: 13, color: Colors.grey),
                  ),
                  Slider(
                    value: _werte[i],
                    min: 0,
                    max: 100,
                    divisions: 20,
                    label: _werte[i].round().toString(),
                    onChanged: (v) => setState(() => _werte[i] = v),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          Center(
            child: ElevatedButton(
              onPressed: _speichern,
              child: const Text('Fertig'),
            ),
          ),
        ],
      ),
    );
  }
}

const List<String> _onlineMeetingDomains = [
  'zoom.us',
  'teams.microsoft.com',
  'meet.google.com',
  'webex.com',
  'meet.jit.si',
  'bigbluebutton',
  'gotomeeting.com',
  'gotomeet.me',
  'join.skype.com',
];

const NotificationDetails _erinnerungDetails = NotificationDetails(
  android: AndroidNotificationDetails(
    'erinnerungen',
    'Erinnerungen',
    channelDescription: 'Erinnerungen für Meetings und Fragebogen',
    importance: Importance.max,
    priority: Priority.high,
  ),
  iOS: DarwinNotificationDetails(),
);

/// Wörter, die im Titel (als ganzes Wort) auch ohne Link als Meeting zählen.
const List<String> _onlineMeetingKeywords = [
  'meeting',
  'zoom',
  'teams',
  'webex',
  'skype',
  'jitsi',
  'call',
];

bool _istOnlineMeeting(Event event) {
  final text =
      '${event.title ?? ''} ${event.location ?? ''} ${event.description ?? ''}'
          .toLowerCase();
  if (_onlineMeetingDomains.any(text.contains)) return true;

  // Kein Link gefunden — dann reicht ein Schlüsselwort im Titel.
  final titel = (event.title ?? '').toLowerCase();
  return _onlineMeetingKeywords.any(
    (wort) => RegExp('\\b$wort\\b').hasMatch(titel),
  );
}

/// Ab dieser ID liegen die Nachhak-Erinnerungen einer laufenden Aufnahme.
/// Sie gehören zur Session, nicht zum Kalender, und werden beim Neuplanen
/// der Kalender-Erinnerungen deshalb bewusst in Ruhe gelassen.
const int _nachhakIdStart = 9000;
const int _nachhakAnzahl = 4;

/// Plant für jedes zukünftige Online-Meeting zwei Erinnerungen:
/// 5 Minuten vor Beginn (Brustgurt anlegen) und zum Ende (stoppen + Fragebogen).
/// Gibt die Anzahl der geplanten Erinnerungen zurück.
Future<int> _planeErinnerungen(List<Event> meetings) async {
  // Alte Kalender-Erinnerungen löschen, damit keine Duplikate entstehen —
  // die Nachhak-Erinnerungen einer laufenden Session bleiben erhalten.
  final offen = await _notifications.pendingNotificationRequests();
  for (final eintrag in offen) {
    if (eintrag.id < _nachhakIdStart) {
      await _notifications.cancel(eintrag.id);
    }
  }

  final jetzt = DateTime.now();
  var id = 1;
  var geplant = 0;

  for (final meeting in meetings) {
    final titel = meeting.title ?? 'Meeting';
    final start = meeting.start;
    final ende = meeting.end;

    // Erinnerung: 5 Minuten vor Beginn -> Brustgurt anlegen.
    if (start != null && start.isAfter(jetzt)) {
      final fuenfVorher = start.subtract(const Duration(minutes: 5));
      final wann = fuenfVorher.isAfter(jetzt) ? fuenfVorher : start;
      await _notifications.zonedSchedule(
        id++,
        'Brustgurt anlegen',
        '"$titel" beginnt gleich. Bitte den Brustgurt anlegen.',
        wann,
        _erinnerungDetails,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: _aufnahmePayload,
      );
      geplant++;
    }

    // Erinnerung: zum geplanten Ende -> stoppen und Fragebogen ausfüllen.
    if (ende != null && ende.isAfter(jetzt)) {
      await _notifications.zonedSchedule(
        id++,
        'Meeting vorbei?',
        '"$titel" sollte zu Ende sein. Wenn ja: Aufnahme stoppen und '
            'Fragebogen ausfüllen.',
        ende,
        _erinnerungDetails,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: _aufnahmePayload,
      );
      geplant++;
    }
  }

  return geplant;
}

/// Hakt nach dem geplanten Meeting-Ende alle 15 Minuten nach, ob das Meeting
/// vorbei ist — für den Fall, dass es länger dauert als eingetragen.
/// Wird beim Stoppen der Session wieder abgeräumt.
Future<void> _planeNachhaken(TZDateTime geplantesEnde, String titel) async {
  await _raeumeNachhakenAb();

  final jetzt = DateTime.now();

  for (var i = 1; i <= _nachhakAnzahl; i++) {
    final wann = geplantesEnde.add(Duration(minutes: 15 * i));
    if (!wann.isAfter(jetzt)) continue;

    await _notifications.zonedSchedule(
      _nachhakIdStart + i,
      'Meeting immer noch?',
      'Läuft "$titel" noch? Wenn es vorbei ist: Aufnahme stoppen.',
      wann,
      _erinnerungDetails,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: _aufnahmePayload,
    );
  }
}

/// Löscht alle noch offenen Nachhak-Erinnerungen.
Future<void> _raeumeNachhakenAb() async {
  for (var i = 0; i <= _nachhakAnzahl; i++) {
    await _notifications.cancel(_nachhakIdStart + i);
  }
}

/// ID der Warnung, dass der Brustgurt die Verbindung verloren hat.
const int _verbindungWegId = 9501;

/// Ab diesem Akkustand (%) wird vor dem Start gewarnt.
const int _akkuWarnGrenze = 20;

/// Link zur Online-Umfrage (SoSci Survey). Steuerbar über das Setup, damit
/// der Fragebogen zentral geändert werden kann, ohne die App neu zu bauen.
const String _umfrageLinkKey = 'umfrageLink';

/// Vorbelegter Standard-Link (SoSci Survey) — damit Teilnehmer nichts eintippen
/// müssen. Im Setup weiterhin änderbar.
const String _umfrageLinkDefault = 'https://www.soscisurvey.de/your-study/';

Future<String> _ladeUmfrageLink() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getString(_umfrageLinkKey) ?? _umfrageLinkDefault;
}

/// Öffnet die Umfrage im Browser und gibt die Proband-ID mit.
/// SoSci speichert den Wert hinter `?r=` als Referenz (REF) im Datensatz.
/// Gibt false zurück, wenn kein Link hinterlegt ist oder er nicht öffnet.
Future<bool> _oeffneUmfrage(String probandId) async {
  final link = await _ladeUmfrageLink();
  if (link.isEmpty) return false;

  final basis = Uri.tryParse(link);
  if (basis == null || !basis.hasScheme) return false;

  final ziel = basis.replace(
    queryParameters: {...basis.queryParameters, 'r': probandId},
  );

  // inAppBrowserView: Die Umfrage öffnet sich IN der App (Browser-Blatt mit
  // "Fertig"-Knopf), läuft aber mit echtem Safari/Chrome darunter — dadurch
  // funktioniert auch der Datei-Upload zuverlässig.
  return launchUrl(ziel, mode: LaunchMode.inAppBrowserView);
}

/// Schlüssel, unter dem die ausgewählten Kalender gespeichert werden.
const String _kalenderIdsKey = 'kalenderIds';

/// Welche Kalender sollen durchsucht werden? Die im Setup ausgewählten —
/// oder als Rückfall der Standard-Kalender, solange nichts ausgewählt wurde.
Future<List<Calendar>> _zuScannendeKalender(List<Calendar> alle) async {
  final prefs = await SharedPreferences.getInstance();
  final ausgewaehlt = prefs.getStringList(_kalenderIdsKey) ?? [];

  if (ausgewaehlt.isNotEmpty) {
    final treffer = alle.where((k) => ausgewaehlt.contains(k.id)).toList();
    if (treffer.isNotEmpty) return treffer;
  }

  return [
    alle.firstWhere((k) => k.isDefault == true, orElse: () => alle.first),
  ];
}

/// Liest die ausgewählten Kalender, erkennt Online-Meetings und plant die
/// Erinnerungen. Gibt die gefundenen Meetings zurück (leer, falls etwas fehlt).
Future<List<Event>> _scanneKalenderUndPlane() async {
  final meetings = await _ladeOnlineMeetings();

  final erlaubt = await _requestNotificationPermission();
  if (erlaubt) {
    await _planeErinnerungen(meetings);
  }

  return meetings;
}

/// Liest die ausgewählten Kalender und gibt die erkannten Online-Meetings
/// zurück — ohne etwas zu planen.
Future<List<Event>> _ladeOnlineMeetings() async {
  final plugin = DeviceCalendarPlugin();

  final permission = await plugin.requestPermissions();
  if (permission.data != true) return [];

  final calendarsResult = await plugin.retrieveCalendars();
  final calendars = calendarsResult.data;
  if (calendars == null || calendars.isEmpty) return [];

  final zuScannen = await _zuScannendeKalender(calendars.toList());

  final now = DateTime.now();
  final params = RetrieveEventsParams(
    startDate: now.subtract(const Duration(days: 365)),
    endDate: now.add(const Duration(days: 365)),
  );

  final events = <Event>[];
  for (final kalender in zuScannen) {
    final result = await plugin.retrieveEvents(kalender.id, params);
    events.addAll(result.data ?? []);
  }

  return events.where(_istOnlineMeeting).toList()
    ..sort((a, b) {
      final aStart = a.start;
      final bStart = b.start;
      if (aStart == null || bStart == null) return 0;
      return aStart.compareTo(bStart);
    });
}

/// Das Online-Meeting, in dessen Zeitfenster wir gerade stecken (mit etwas
/// Vorlauf, weil die Aufnahme meist kurz vor dem Start beginnt).
Future<Event?> _aktuellesMeeting() async {
  final meetings = await _ladeOnlineMeetings();
  final jetzt = DateTime.now();

  for (final meeting in meetings) {
    final start = meeting.start;
    final ende = meeting.end;
    if (start == null || ende == null) continue;

    final fenster = start.subtract(const Duration(minutes: 15));
    if (jetzt.isAfter(fenster) && jetzt.isBefore(ende)) return meeting;
  }
  return null;
}

class MeetingsScreen extends StatefulWidget {
  const MeetingsScreen({super.key});

  @override
  State<MeetingsScreen> createState() => _MeetingsScreenState();
}

class _MeetingsScreenState extends State<MeetingsScreen> {
  bool _laedt = true;
  List<Event> _kommendeMeetings = [];

  @override
  void initState() {
    super.initState();
    _laden();
  }

  Future<void> _laden() async {
    setState(() => _laedt = true);

    final alle = await _scanneKalenderUndPlane();

    // Nur kommende Meetings behalten (Ende noch in der Zukunft).
    final jetzt = DateTime.now();
    final kommende = alle.where((m) {
      final ende = m.end ?? m.start;
      return ende != null && ende.isAfter(jetzt);
    }).toList();

    if (!mounted) return;
    setState(() {
      _kommendeMeetings = kommende;
      _laedt = false;
    });
  }

  String _formatDateTime(DateTime? dt) {
    if (dt == null) return '--';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.day)}.${two(dt.month)}. ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nächste Online-Meetings'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Aktualisieren',
            onPressed: _laedt ? null : _laden,
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_laedt) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_kommendeMeetings.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'Keine kommenden Online-Meetings gefunden.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, color: Colors.grey),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final meeting in _kommendeMeetings)
          Card(
            child: ListTile(
              leading: const Icon(Icons.video_call),
              title: Text(meeting.title ?? '(ohne Titel)'),
              subtitle: Text(
                '${_formatDateTime(meeting.start)} - ${_formatDateTime(meeting.end)}',
              ),
            ),
          ),
      ],
    );
  }
}

class KalenderAuswahlScreen extends StatefulWidget {
  const KalenderAuswahlScreen({super.key});

  @override
  State<KalenderAuswahlScreen> createState() => _KalenderAuswahlScreenState();
}

class _KalenderAuswahlScreenState extends State<KalenderAuswahlScreen> {
  bool _laedt = true;
  bool _speichert = false;
  List<Calendar> _kalender = [];
  final Set<String> _ausgewaehlt = {};

  @override
  void initState() {
    super.initState();
    _laden();
  }

  Future<void> _laden() async {
    final plugin = DeviceCalendarPlugin();
    final permission = await plugin.requestPermissions();
    if (permission.data != true) {
      if (!mounted) return;
      setState(() => _laedt = false);
      return;
    }

    final result = await plugin.retrieveCalendars();
    final prefs = await SharedPreferences.getInstance();
    final gespeichert = prefs.getStringList(_kalenderIdsKey) ?? [];

    if (!mounted) return;
    setState(() {
      _kalender = result.data?.toList() ?? [];
      _ausgewaehlt
        ..clear()
        ..addAll(gespeichert);
      _laedt = false;
    });
  }

  Future<void> _fertig() async {
    setState(() => _speichert = true);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kalenderIdsKey, _ausgewaehlt.toList());

    // Mit der neuen Auswahl sofort neu scannen und Erinnerungen neu planen.
    await _scanneKalenderUndPlane();

    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Kalender auswählen')),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_laedt) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_kalender.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'Keine Kalender gefunden oder keine Berechtigung erteilt.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, color: Colors.grey),
          ),
        ),
      );
    }

    return Column(
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Text(
            'Welche Kalender sollen nach Online-Meetings durchsucht werden?\n'
            'Wird nichts ausgewählt, nimmt die App den Standard-Kalender.',
            style: TextStyle(fontSize: 14, color: Colors.grey),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: TextButton(
              onPressed: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (context) => const KalenderHilfeScreen(),
                  ),
                );
                // Nach der Anleitung die Liste neu laden — vielleicht wurde
                // gerade ein Konto hinzugefügt.
                _laden();
              },
              child: const Text('Mein Kalender fehlt in der Liste?'),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              for (final kalender in _kalender)
                CheckboxListTile(
                  title: Text(kalender.name ?? '(ohne Namen)'),
                  subtitle: kalender.accountName != null
                      ? Text(kalender.accountName!)
                      : null,
                  value: _ausgewaehlt.contains(kalender.id),
                  onChanged: (an) {
                    final id = kalender.id;
                    if (id == null) return;
                    setState(() {
                      if (an == true) {
                        _ausgewaehlt.add(id);
                      } else {
                        _ausgewaehlt.remove(id);
                      }
                    });
                  },
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _speichert ? null : _fertig,
              child: Text(_speichert ? 'Speichere ...' : 'Fertig'),
            ),
          ),
        ),
      ],
    );
  }
}

class KalenderHilfeScreen extends StatelessWidget {
  const KalenderHilfeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Kalender fehlt?')),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: const [
                Text(
                  'So machst du deinen Kalender sichtbar',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 8),
                Text(
                  'Dein Kalender-Konto muss einmal in den Handy-Einstellungen '
                  'hinterlegt werden — nicht nur in einer Kalender-App. '
                  'Deine gewohnte App kannst du danach ganz normal weiter nutzen.',
                  style: TextStyle(fontSize: 14, color: Colors.grey),
                ),
                SizedBox(height: 16),
                Text(
                  'iPhone',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 4),
                Text(
                  '1. Einstellungen öffnen\n'
                  '2. „Apps" → „Kalender" → „Kalenderaccounts"\n'
                  '3. „Account hinzufügen" antippen\n'
                  '4. Anbieter wählen (z.B. Google, Microsoft Exchange) und anmelden\n'
                  '5. Den Schalter „Kalender" einschalten',
                  style: TextStyle(fontSize: 14),
                ),
                SizedBox(height: 16),
                Text(
                  'Android mit Outlook',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 4),
                Text(
                  '1. Outlook-App öffnen\n'
                  '2. Profilbild oben links → Zahnrad (Einstellungen)\n'
                  '3. Dein Konto antippen\n'
                  '4. „Kalender synchronisieren" einschalten',
                  style: TextStyle(fontSize: 14),
                ),
                SizedBox(height: 16),
                Text(
                  'Android mit Google-Konto',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 4),
                Text(
                  '1. Einstellungen öffnen\n'
                  '2. „Passwörter & Konten" (o.ä.)\n'
                  '3. „Konto hinzufügen" → Google → anmelden\n'
                  '4. Kalender-Synchronisierung für das Konto einschalten',
                  style: TextStyle(fontSize: 14),
                ),
                SizedBox(height: 16),
                Text(
                  'Danach zurückgehen — die Kalender-Liste wird neu geladen.',
                  style: TextStyle(fontSize: 14, fontStyle: FontStyle.italic),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Zurück zur Kalender-Auswahl'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
