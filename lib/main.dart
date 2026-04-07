import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

const String _defaultBroker = 'broker.hivemq.com';
const int _defaultPort = 1883;
const String _statusTopic = 'alarmclock/status';
const String _settingsTopic = 'alarmclock/settings';

const Color _bg = Color(0xFF000000);
const Color _panel = Color(0xFF111111);
const Color _panelBorder = Color(0xFF222222);
const Color _fg = Color(0xFFFFFFFF);
const Color _muted = Color(0xFF666666);
const Color _accent = Color(0xFFFF3B30);

void main() {
  runApp(const AlarmControllerApp());
}

class AlarmControllerApp extends StatelessWidget {
  const AlarmControllerApp({super.key, this.enableMqtt = true});

  final bool enableMqtt;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mini Alarm Controller',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: false,
        scaffoldBackgroundColor: _bg,
        colorScheme: const ColorScheme.dark(
          surface: _panel,
          onSurface: _fg,
          primary: _fg,
          onPrimary: _bg,
        ),
        textTheme: ThemeData.dark().textTheme.apply(
              bodyColor: _fg,
              displayColor: _fg,
              fontFamily: 'monospace',
            ),
        cardTheme: const CardThemeData(
          color: _panel,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(6)),
            side: BorderSide(color: _panelBorder, width: 1),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: _fg,
            side: const BorderSide(color: _fg),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            textStyle: const TextStyle(
              fontFamily: 'monospace',
              letterSpacing: 1.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: _fg,
            textStyle: const TextStyle(
              fontFamily: 'monospace',
              letterSpacing: 1.1,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      home: AlarmControllerPage(enableMqtt: enableMqtt),
    );
  }
}

class AlarmControllerPage extends StatefulWidget {
  const AlarmControllerPage({super.key, this.enableMqtt = true});

  final bool enableMqtt;

  @override
  State<AlarmControllerPage> createState() => _AlarmControllerPageState();
}

class _AlarmControllerPageState extends State<AlarmControllerPage> {
  MqttServerClient? _mqttClient;
  bool _isDisposing = false;

  late final TextEditingController _brokerController;
  late final TextEditingController _portController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;

  String _broker = _defaultBroker;
  int _port = _defaultPort;
  String _username = '';
  String _password = '';
  bool _useTls = false;

  TimeOfDay _alarmTime = const TimeOfDay(hour: 7, minute: 30);
  bool _use24h = true;
  bool _enabled = true;
  double _snoozeMinutes = 5;

  int _buzzOnMs = 200;
  int _buzzOffMs = 200;
  int _buzzRepeat = 10;

  int _lampOnMs = 500;
  int _lampOffMs = 500;
  int _lampRepeat = 20;

  int _displayBlink = 5;

  bool _isConnected = false;
  String _lastStatus = 'No status received yet';

  @override
  void initState() {
    super.initState();
    _brokerController = TextEditingController(text: _broker);
    _portController = TextEditingController(text: _port.toString());
    _usernameController = TextEditingController(text: _username);
    _passwordController = TextEditingController(text: _password);
    if (widget.enableMqtt) {
      unawaited(_setupMqtt());
    }
  }

  @override
  void dispose() {
    _isDisposing = true;
    _mqttClient
      ?..onConnected = null
      ..onDisconnected = null
      ..disconnect();
    _brokerController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _setupMqtt() async {
    _mqttClient
      ?..onConnected = null
      ..onDisconnected = null
      ..disconnect();

    final broker = _broker.trim();
    final username = _username.trim();
    final password = _password.trim();

    final client = MqttServerClient(
      broker,
      'flutter_client_${DateTime.now().millisecondsSinceEpoch}',
    );

    client.port = 8883;
    client.secure = true;
    // client.onBadCertificate = (_) => true;  ✅ safest
    client.keepAlivePeriod = 20;

    client.setProtocolV311();

    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(client.clientIdentifier)
        .authenticateAs(username, password)
        .withProtocolVersion(4)
        .startClean();

    client.logging(on: true);

    client.onConnected = _onConnected;
    client.onDisconnected = _onDisconnected;
    client.onSubscribed = (topic) {
      debugPrint('MQTT subscribed: $topic');
    };

    _mqttClient = client;

    debugPrint(
      'MQTT connecting to $broker:8883 tls=true user=${username.isEmpty ? 'none' : username}',
    );
    debugPrint('ProtocolName=MQTT, ProtocolVersion=4');
    debugPrint('MQTT username=${username.isEmpty ? 'none' : username}');
    debugPrint('MQTT connect() starting');

    try {
      await client.connect();
      debugPrint('CONNECTED SUCCESS');
    } catch (e) {
      debugPrint('FAILED: $e');
      client.disconnect();
      if (mounted) {
        setState(() {
          _isConnected = false;
          _lastStatus = 'MQTT connection failed: $e';
        });
      }
      return;
    }

    final status = client.connectionStatus;
    if (status?.state == MqttConnectionState.connected) {
      debugPrint('MQTT CONNECTED');
      if (mounted) {
        setState(() {
          _isConnected = true;
          _lastStatus = 'LIVE';
        });
      }

      client.subscribe(_statusTopic, MqttQos.atLeastOnce);
      debugPrint('MQTT subscribe: $_statusTopic');

      client.updates?.listen((events) {
        if (events.isEmpty) return;
        final payload = events.first.payload as MqttPublishMessage;
        final text = MqttPublishPayload.bytesToStringAsString(payload.payload.message);
        debugPrint('MQTT incoming: $_statusTopic -> $text');
        if (mounted) {
          setState(() {
            _lastStatus = text;
          });
        }
      });

      final testPayload = MqttClientPayloadBuilder()..addString('{"status":"app_connected"}');
      debugPrint('MQTT publish: $_statusTopic -> {"status":"app_connected"}');
      client.publishMessage(
        _statusTopic,
        MqttQos.atLeastOnce,
        testPayload.payload!,
      );
    } else {
      debugPrint('MQTT FAILED: $status');
      client.disconnect();
      if (mounted) {
        setState(() {
          _isConnected = false;
          _lastStatus = 'OFFLINE';
        });
      }
    }
  }

  void _onConnected() {
    if (!mounted || _isDisposing) return;
    debugPrint('MQTT onConnected');
    setState(() => _isConnected = true);
  }

  void _onDisconnected() {
    if (!mounted || _isDisposing) return;
    debugPrint('MQTT onDisconnected');
    setState(() {
      _isConnected = false;
      _lastStatus = 'OFFLINE';
    });
  }

  String _formatTime(TimeOfDay t) {
    if (_use24h) {
      final hh = t.hour.toString().padLeft(2, '0');
      final mm = t.minute.toString().padLeft(2, '0');
      return '$hh:$mm';
    }
    final hour12 = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final mm = t.minute.toString().padLeft(2, '0');
    final ampm = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour12:$mm $ampm';
  }

  Future<void> _pickTime() async {
    final selected = await showTimePicker(
      context: context,
      initialTime: _alarmTime,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: _use24h),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    if (selected != null) setState(() => _alarmTime = selected);
  }

  Future<void> _publishJson(Map<String, dynamic> payload) async {
    if (!_isConnected) {
      _showToast('Not connected to MQTT broker');
      return;
    }
    final builder = MqttClientPayloadBuilder()..addString(jsonEncode(payload));
    debugPrint('MQTT publish: $_settingsTopic -> ${jsonEncode(payload)}');
    _mqttClient?.publishMessage(_settingsTopic, MqttQos.atLeastOnce, builder.payload!);
  }

  Future<void> _applyConnectionSettings() async {
    final brokerText = _brokerController.text.trim();
    final parsedPort = int.tryParse(_portController.text.trim());
    final usernameText = _usernameController.text.trim();
    final passwordText = _passwordController.text;
    if (brokerText.isEmpty) {
      _showToast('Broker cannot be empty');
      return;
    }
    if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
      _showToast('Port must be between 1 and 65535');
      return;
    }
    setState(() {
      _broker = brokerText;
      _port = parsedPort;
      _username = usernameText;
      _password = passwordText;
      _isConnected = false;
      _lastStatus = 'Applying connection settings...';
    });
    if (widget.enableMqtt) await _setupMqtt();
    _showToast('Connection settings updated');
  }

  Future<void> _sendSettings() async {
    await _publishJson({
      'hour': _alarmTime.hour,
      'minute': _alarmTime.minute,
      'enabled': _enabled,
      'buzz_on_ms': _buzzOnMs,
      'buzz_off_ms': _buzzOffMs,
      'buzz_repeat': _buzzRepeat,
      'lamp_on_ms': _lampOnMs,
      'lamp_off_ms': _lampOffMs,
      'lamp_repeat': _lampRepeat,
      'display_blink': _displayBlink,
      'snooze_minutes': _snoozeMinutes.round(),
    });
    _showToast('Settings sent successfully');
  }

  Future<void> _sendCommand(String command) async {
    await _publishJson({'command': command});
    _showToast('Command "$command" sent');
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          backgroundColor: _panel,
          content: Text(message.toUpperCase(), style: const TextStyle(fontFamily: 'monospace')),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final isAlarmActive = _enabled;
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                decoration: BoxDecoration(
                  color: _panel,
                  border: Border.all(color: _panelBorder),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Column(
                  children: [
                    const Text(
                      'ALARM OS',
                      style: TextStyle(
                        color: _fg,
                        letterSpacing: 3,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Center(
                      child: Text(
                        _formatTime(_alarmTime),
                        style: const TextStyle(
                          fontSize: 58,
                          letterSpacing: 2.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'ALARM · ${_formatTime(_alarmTime)}',
                      style: const TextStyle(
                        color: _muted,
                        letterSpacing: 1.4,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _StatusPill(
                          label: _isConnected ? 'LIVE' : 'OFFLINE',
                          active: _isConnected,
                        ),
                        const SizedBox(width: 8),
                        _StatusPill(
                          label: _use24h ? '24H' : '12H',
                          active: true,
                        ),
                        const SizedBox(width: 8),
                        _StatusPill(
                          label: isAlarmActive ? 'ARMED' : 'DISARMED',
                          active: isAlarmActive,
                          accent: isAlarmActive,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    GestureDetector(
                      onTap: () async {
                        setState(() => _enabled = !_enabled);
                        await _publishJson({'enabled': _enabled});
                      },
                      child: Text(
                        _enabled ? 'ON' : 'OFF',
                        style: TextStyle(
                          color: _enabled ? _accent : _fg,
                          fontSize: 22,
                          letterSpacing: 2.8,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Center(
                child: GestureDetector(
                  onTap: () async {
                    setState(() => _enabled = !_enabled);
                    await _publishJson({'enabled': _enabled});
                  },
                  child: Text(_enabled ? 'ON' : 'OFF', style: TextStyle(color: _enabled ? _accent : _fg, fontSize: 22)),
                ),
              ),
              const SizedBox(height: 18),
              _panelCard(
                title: 'MQTT CONNECTION',
                child: Column(
                  children: [
                    _lineField(_brokerController, 'BROKER'),
                    const SizedBox(height: 14),
                    _lineField(_portController, 'PORT', number: true),
                    const SizedBox(height: 14),
                    _lineField(_usernameController, 'USERNAME'),
                    const SizedBox(height: 14),
                    _lineField(_passwordController, 'PASSWORD', obscureText: true),
                    const SizedBox(height: 14),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('TLS / SSL', style: TextStyle(letterSpacing: 1.1)),
                      subtitle: const Text(
                        'secure connection for cloud brokers',
                        style: TextStyle(color: _muted, fontSize: 12),
                      ),
                      value: _useTls,
                      onChanged: (v) => setState(() => _useTls = v),
                    ),
                    const SizedBox(height: 6),
                    Row(children: [
                      OutlinedButton(onPressed: _applyConnectionSettings, child: const Text('APPLY & RECONNECT')),
                      const Spacer(),
                      Text(_isConnected ? 'CONNECTED' : 'OFFLINE', style: const TextStyle(color: _muted, letterSpacing: 1.1)),
                    ]),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              _panelCard(
                title: 'SET',
                child: Column(children: [
                  _step('HOUR', _alarmTime.hour, 0, 23, (v) => setState(() => _alarmTime = TimeOfDay(hour: v, minute: _alarmTime.minute))),
                  const SizedBox(height: 12),
                  _step('MINUTE', _alarmTime.minute, 0, 59, (v) => setState(() => _alarmTime = TimeOfDay(hour: _alarmTime.hour, minute: v))),
                  const SizedBox(height: 12),
                  _step('SNOOZE', _snoozeMinutes.round(), 1, 30, (v) => setState(() => _snoozeMinutes = v.toDouble())),
                  const SizedBox(height: 12),
                  Row(children: [
                    const Text('TIME FORMAT', style: TextStyle(color: _muted)),
                    const Spacer(),
                    GestureDetector(onTap: () => setState(() => _use24h = !_use24h), child: Text(_use24h ? '24H' : '12H', style: const TextStyle(letterSpacing: 1.2))),
                  ]),
                  const SizedBox(height: 12),
                  Wrap(spacing: 10, children: [
                    OutlinedButton(onPressed: _pickTime, child: const Text('PICK TIME')),
                    OutlinedButton(onPressed: _sendSettings, child: const Text('CONFIRM')),
                  ]),
                ]),
              ),
              const SizedBox(height: 14),
              _panelCard(
                title: 'PATTERN',
                child: Column(children: [
                  _step('BUZZ ON', _buzzOnMs, 1, 10000, (v) => setState(() => _buzzOnMs = v)),
                  _step('BUZZ OFF', _buzzOffMs, 1, 10000, (v) => setState(() => _buzzOffMs = v)),
                  _step('BUZZ REPEATS', _buzzRepeat, 1, 1000, (v) => setState(() => _buzzRepeat = v)),
                  _step('LAMP ON', _lampOnMs, 1, 10000, (v) => setState(() => _lampOnMs = v)),
                  _step('LAMP OFF', _lampOffMs, 1, 10000, (v) => setState(() => _lampOffMs = v)),
                  _step('LAMP REPEATS', _lampRepeat, 1, 1000, (v) => setState(() => _lampRepeat = v)),
                  _step('DISPLAY BLINK', _displayBlink, 1, 20, (v) => setState(() => _displayBlink = v)),
                  const SizedBox(height: 14),
                  LampBlinkPreview(onMs: _lampOnMs, offMs: _lampOffMs, repeat: _lampRepeat),
                  const SizedBox(height: 14),
                  OutlinedButton(onPressed: _sendSettings, child: const Text('CONFIRM')),
                ]),
              ),
              const SizedBox(height: 14),
              _panelCard(
                title: 'STATUS',
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(border: Border.all(color: _panelBorder), borderRadius: BorderRadius.circular(6)),
                    child: Text(_lastStatus.toUpperCase(), style: const TextStyle(height: 1.35, letterSpacing: 0.4)),
                  ),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: OutlinedButton(onPressed: () => _sendCommand('dismiss'), child: const Text('DISMISS'))),
                    const SizedBox(width: 10),
                    Expanded(child: OutlinedButton(onPressed: () => _sendCommand('cancel_snooze'), child: const Text('CANCEL SNOOZE'))),
                  ])
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _panelCard({required String title, required Widget child}) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(color: _muted, letterSpacing: 1.5, fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 14),
          child,
        ]),
      ),
    );
  }

  Widget _lineField(
    TextEditingController c,
    String label, {
    bool number = false,
    bool obscureText = false,
  }) {
    return TextField(
      controller: c,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      obscureText: obscureText,
      obscuringCharacter: '•',
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: _muted, letterSpacing: 1.1),
        enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _panelBorder)),
        focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _fg)),
        isDense: true,
      ),
    );
  }

  Widget _step(String label, int value, int min, int max, ValueChanged<int> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: _muted, letterSpacing: 1.1)),
        const SizedBox(height: 6),
        Row(children: [
          _StepButton(label: '−', onTap: () => onChanged((value - 1).clamp(min, max))),
          Expanded(child: Center(child: Text('$value', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w500, letterSpacing: 1.2)))),
          _StepButton(label: '+', onTap: () => onChanged((value + 1).clamp(min, max))),
        ]),
      ]),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        width: 36,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(border: Border.all(color: _fg), borderRadius: BorderRadius.circular(6)),
        child: Text(label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.active, this.accent = false});

  final String label;
  final bool active;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final borderColor = accent && active ? _accent : _panelBorder;
    final textColor = active ? _fg : _muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: textColor,
          fontSize: 11,
          letterSpacing: 1.3,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class LampBlinkPreview extends StatefulWidget {
  const LampBlinkPreview({super.key, required this.onMs, required this.offMs, required this.repeat});

  final int onMs;
  final int offMs;
  final int repeat;

  @override
  State<LampBlinkPreview> createState() => _LampBlinkPreviewState();
}

class _LampBlinkPreviewState extends State<LampBlinkPreview> {
  Timer? _timer;
  int _phase = 0;

  bool get _isOn => _phase.isEven;
  int get _totalPhases => (widget.repeat * 2).clamp(2, 2000);

  @override
  void initState() {
    super.initState();
    _startLoop();
  }

  @override
  void didUpdateWidget(covariant LampBlinkPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onMs != widget.onMs || oldWidget.offMs != widget.offMs || oldWidget.repeat != widget.repeat) {
      _startLoop();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startLoop() {
    _timer?.cancel();
    _phase = 0;
    _scheduleNext();
  }

  void _scheduleNext() {
    final d = (_isOn ? widget.onMs : widget.offMs).clamp(1, 10000);
    _timer = Timer(Duration(milliseconds: d), () {
      if (!mounted) return;
      setState(() => _phase = (_phase + 1) % _totalPhases);
      _scheduleNext();
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _startLoop,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(border: Border.all(color: _panelBorder), borderRadius: BorderRadius.circular(4)),
        child: Row(
          children: List.generate(24, (i) {
            final active = _isOn ? i.isEven : i.isOdd;
            return Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 1),
                height: 12,
                color: active ? _fg : _bg,
              ),
            );
          }),
        ),
      ),
    );
  }
}
/*

  }
}
        brightness: Brightness.dark,
        useMaterial3: false,
        scaffoldBackgroundColor: _bg,
        colorScheme: const ColorScheme.dark(
          surface: _panel,
          onSurface: _fg,
          primary: _fg,
          onPrimary: _bg,
        ),
        textTheme: ThemeData.dark().textTheme.apply(
              bodyColor: _fg,
              displayColor: _fg,
              fontFamily: 'monospace',
            ),
        cardTheme: CardTheme(
          color: _panel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(4),
            side: const BorderSide(color: _panelBorder, width: 1),
          ),
          margin: EdgeInsets.zero,
          elevation: 0,
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: _fg,
            side: const BorderSide(color: _fg, width: 1),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            textStyle: const TextStyle(
              fontFamily: 'monospace',
              letterSpacing: 1.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      home: AlarmControllerPage(enableMqtt: enableMqtt),
    );
  }
}

class AlarmControllerPage extends StatefulWidget {
  const AlarmControllerPage({super.key, this.enableMqtt = true});

  final bool enableMqtt;

  @override
  State<AlarmControllerPage> createState() => _AlarmControllerPageState();
}

class _AlarmControllerPageState extends State<AlarmControllerPage> {
  MqttServerClient? _mqttClient;
  bool _isDisposing = false;
  late final TextEditingController _brokerController;
  late final TextEditingController _portController;

  String _broker = _defaultBroker;
  int _port = _defaultPort;

  TimeOfDay _alarmTime = const TimeOfDay(hour: 7, minute: 30);
  bool _use24h = true;
  bool _enabled = true;
  double _snoozeMinutes = 5;

  int _buzzOnMs = 200;
  int _buzzOffMs = 200;
  int _buzzRepeat = 10;

  int _lampOnMs = 500;
  int _lampOffMs = 500;
  int _lampRepeat = 20;

  int _displayBlink = 5;

  bool _isConnected = false;
  String _lastStatus = 'No status received yet';

  @override
  void initState() {
    super.initState();
    _brokerController = TextEditingController(text: _broker);
    _portController = TextEditingController(text: _port.toString());
    if (widget.enableMqtt) {
      unawaited(_setupMqtt());
    }
  }

  @override
  void dispose() {
    _isDisposing = true;
    _mqttClient
      ?..onConnected = null
      ..onDisconnected = null
      ..disconnect();
    _brokerController.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _setupMqtt() async {
    _mqttClient
      ?..onConnected = null
      ..onDisconnected = null
      ..disconnect();

    final clientId = 'mini_alarm_${DateTime.now().millisecondsSinceEpoch}';
    _mqttClient = MqttServerClient.withPort(_broker, clientId, _port)
      ..logging(on: false)
      ..keepAlivePeriod = 20
      ..autoReconnect = true
      ..onConnected = _onConnected
      ..onDisconnected = _onDisconnected
      ..onSubscribed = (_) {}
      ..connectionMessage = MqttConnectMessage()
          .withClientIdentifier(clientId)
          .startClean()
          .withWillQos(MqttQos.atLeastOnce);

    try {
      await _mqttClient?.connect();
    } catch (_) {
      _mqttClient?.disconnect();
      if (mounted) {
        setState(() {
          _isConnected = false;
          _lastStatus = 'MQTT connection failed';
        });
      }
      return;
    }

    if (_mqttClient?.connectionStatus?.state == MqttConnectionState.connected) {
      _mqttClient?.subscribe(_statusTopic, MqttQos.atLeastOnce);
      _mqttClient?.updates?.listen((events) {
        if (events.isEmpty) return;
        final payload = events.first.payload as MqttPublishMessage;
        final text = MqttPublishPayload.bytesToStringAsString(
          payload.payload.message,
        );
        if (mounted) {
          setState(() {
            _lastStatus = text;
          });
        }
      });
    }
  }

  void _onConnected() {
    if (!mounted || _isDisposing) return;
    setState(() {
      _isConnected = true;
    });
  }

  void _onDisconnected() {
    if (!mounted || _isDisposing) return;
    setState(() {
      _isConnected = false;
    });
  }

  String _formatTime(TimeOfDay t) {
    if (_use24h) {
      final hh = t.hour.toString().padLeft(2, '0');
      final mm = t.minute.toString().padLeft(2, '0');
      return '$hh:$mm';
    }
    final hour12 = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final mm = t.minute.toString().padLeft(2, '0');
    final ampm = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour12:$mm $ampm';
  }

  Future<void> _pickTime() async {
    final selected = await showTimePicker(
      context: context,
      initialTime: _alarmTime,
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: _use24h),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
    if (selected != null) {
      setState(() {
        _alarmTime = selected;
      });
    }
  }

  Future<void> _publishJson(Map<String, dynamic> payload) async {
    if (!_isConnected) {
      _showToast('Not connected to MQTT broker');
      return;
    }
    final builder = MqttClientPayloadBuilder()
      ..addString(jsonEncode(payload));
    _mqttClient?.publishMessage(
      _settingsTopic,
      MqttQos.atLeastOnce,
      builder.payload!,
    );
  }

  Future<void> _applyConnectionSettings() async {
    final brokerText = _brokerController.text.trim();
    final portText = _portController.text.trim();
    final parsedPort = int.tryParse(portText);

    if (brokerText.isEmpty) {
      _showToast('Broker cannot be empty');
      return;
    }
    if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
      _showToast('Port must be between 1 and 65535');
      return;
    }

    setState(() {
      _broker = brokerText;
      _port = parsedPort;
      _isConnected = false;
      _lastStatus = 'Applying connection settings...';
    });

    if (widget.enableMqtt) {
      await _setupMqtt();
    }

    _showToast('Connection settings updated');
  }

  Future<void> _sendSettings() async {
    final payload = {
      'hour': _alarmTime.hour,
      'minute': _alarmTime.minute,
      'enabled': _enabled,
      'buzz_on_ms': _buzzOnMs,
      'buzz_off_ms': _buzzOffMs,
      'buzz_repeat': _buzzRepeat,
      'lamp_on_ms': _lampOnMs,
      'lamp_off_ms': _lampOffMs,
      'lamp_repeat': _lampRepeat,
      'display_blink': _displayBlink,
      'snooze_minutes': _snoozeMinutes.round(),
    };

    await _publishJson(payload);
    _showToast('Settings sent successfully');
  }

  Future<void> _sendCommand(String command) async {
    await _publishJson({'command': command});
    _showToast('Command "$command" sent');
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          backgroundColor: _panel,
          content: Text(
            '',
            style: TextStyle(fontFamily: 'monospace', color: _fg),
          ),
        ),
      );
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          backgroundColor: _panel,
          content: Text(
            message.toUpperCase(),
            style: const TextStyle(fontFamily: 'monospace', color: _fg),
          ),
        ),
      );
  }

  Widget _sectionCard({required String title, required Widget child}) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title.toUpperCase(),
              style: const TextStyle(
                color: _muted,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mini Alarm Controller'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Row(
              children: [
                Icon(
                  _isConnected ? Icons.cloud_done : Icons.cloud_off,
                  color: _isConnected ? Colors.greenAccent : Colors.redAccent,
                ),
                  final alarmStateColor = _enabled ? _accent : _fg;
                const SizedBox(width: 6),
                      const SizedBox(height: 12),
                      TextField(
                        padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                        decoration: const InputDecoration(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          labelText: 'Broker',
                            const Center(
                              child: Text(
                                'ALARM OS',
                                style: TextStyle(
                                  color: _muted,
                                  letterSpacing: 2.2,
                                  fontSize: 12,
                                ),
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                            const SizedBox(height: 20),
                            Center(
                              child: Text(
                                _formatTime(_alarmTime),
                                style: const TextStyle(
                                  fontSize: 56,
                                  fontWeight: FontWeight.w500,
                                  letterSpacing: 2,
                                ),
                      Slider(
                        value: _snoozeMinutes,
                            const SizedBox(height: 10),
                            Center(
                              child: Text(
                                'ALARM · ${_formatTime(_alarmTime)}',
                                style: const TextStyle(color: _muted, letterSpacing: 1.2),
                              ),
                            ),
                            const SizedBox(height: 18),
                            Center(
                              child: GestureDetector(
                                onTap: () async {
                                  setState(() => _enabled = !_enabled);
                                  await _publishJson({'enabled': _enabled});
                                },
                                child: Text(
                                  _enabled ? 'ON' : 'OFF',
                                  style: TextStyle(
                                    color: alarmStateColor,
                                    fontSize: 22,
                                    letterSpacing: 2.2,
                                    fontWeight: FontWeight.w700,
                                  ),
                      Row(
                        children: [
                          Expanded(
                            const SizedBox(height: 24),
                            const Divider(color: _panelBorder, height: 1),
                            const SizedBox(height: 16),
                            const Center(
                              child: Text(
                                'SET  ·  PATTERN  ·  STATUS',
                                style: TextStyle(color: _muted, letterSpacing: 1.3),
                        children: [
                          Expanded(
                            const SizedBox(height: 26),

                            _sectionCard(
                              title: 'MQTT CONNECTION',
                              child: Column(
                                children: [
                                  TextField(
                                    controller: _brokerController,
                                    style: const TextStyle(color: _fg, fontFamily: 'monospace'),
                                    decoration: const InputDecoration(
                                      labelText: 'BROKER',
                                      labelStyle: TextStyle(color: _muted),
                                      enabledBorder: UnderlineInputBorder(
                                        borderSide: BorderSide(color: _panelBorder),
                                      ),
                                      focusedBorder: UnderlineInputBorder(
                                        borderSide: BorderSide(color: _fg),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  TextField(
                                    controller: _portController,
                                    keyboardType: TextInputType.number,
                                    style: const TextStyle(color: _fg, fontFamily: 'monospace'),
                                    decoration: const InputDecoration(
                                      labelText: 'PORT',
                                      labelStyle: TextStyle(color: _muted),
                                      enabledBorder: UnderlineInputBorder(
                                        borderSide: BorderSide(color: _panelBorder),
                                      ),
                                      focusedBorder: UnderlineInputBorder(
                                        borderSide: BorderSide(color: _fg),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  Row(
                                    children: [
                                      OutlinedButton(
                                        onPressed: _applyConnectionSettings,
                                        child: const Text('APPLY & RECONNECT'),
                                      ),
                                      const Spacer(),
                                      Text(
                                        _isConnected ? 'CONNECTED' : 'OFFLINE',
                                        style: const TextStyle(color: _muted),
                                      ),
                                    ],
                                  ),
                                ],
                      Slider(
                        value: _displayBlink.toDouble(),

                            const SizedBox(height: 12),
                            _sectionCard(
                              title: '_ SET ALARM _',
                              child: Column(
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _NumberField(
                                          label: 'HOUR',
                                          initialValue: _alarmTime.hour,
                                          min: 0,
                                          max: 23,
                                          onChanged: (v) =>
                                              setState(() => _alarmTime = TimeOfDay(hour: v, minute: _alarmTime.minute)),
                                        ),
                                      ),
                                      const SizedBox(width: 28),
                                      Expanded(
                                        child: _NumberField(
                                          label: 'MINUTE',
                                          initialValue: _alarmTime.minute,
                                          min: 0,
                                          max: 59,
                                          onChanged: (v) =>
                                              setState(() => _alarmTime = TimeOfDay(hour: _alarmTime.hour, minute: v)),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 20),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text('TIME FORMAT', style: TextStyle(color: _muted)),
                                      GestureDetector(
                                        onTap: () => setState(() => _use24h = !_use24h),
                                        child: Text(
                                          _use24h ? '24H' : '12H',
                                          style: const TextStyle(letterSpacing: 1.4),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 20),
                                  _InlineStepper(
                                    label: 'SNOOZE',
                                    valueText: '${_snoozeMinutes.round().toString().padLeft(2, '0')} MIN',
                                    onMinus: () => setState(() => _snoozeMinutes = (_snoozeMinutes - 1).clamp(1, 30)),
                                    onPlus: () => setState(() => _snoozeMinutes = (_snoozeMinutes + 1).clamp(1, 30)),
                                  ),
                                  const SizedBox(height: 20),
                                  OutlinedButton(
                                    onPressed: _pickTime,
                                    child: const Text('PICK TIME'),
                                  ),
                                  const SizedBox(height: 12),
                                  OutlinedButton(
                                    onPressed: _sendSettings,
                                    child: const Text('CONFIRM'),
                                  ),
                                ],
                      Wrap(
                        spacing: 12,

                        runSpacing: 12,
                            _sectionCard(
                              title: '_ PATTERN _',
                              child: Column(
                                children: [
                                  _NumberField(
                                    label: 'BUZZ ON (MS)',
                                    initialValue: _buzzOnMs,
                                    min: 1,
                                    max: 10000,
                                    onChanged: (v) => setState(() => _buzzOnMs = v),
                                  ),
                                  const SizedBox(height: 14),
                                  _NumberField(
                                    label: 'BUZZ OFF (MS)',
                                    initialValue: _buzzOffMs,
                                    min: 1,
                                    max: 10000,
                                    onChanged: (v) => setState(() => _buzzOffMs = v),
                                  ),
                                  const SizedBox(height: 14),
                                  _NumberField(
                                    label: 'BUZZ REPEATS',
                                    initialValue: _buzzRepeat,
                                    min: 1,
                                    max: 1000,
                                    onChanged: (v) => setState(() => _buzzRepeat = v),
                                  ),
                                  const SizedBox(height: 14),
                                  _NumberField(
                                    label: 'LAMP ON (MS)',
                                    initialValue: _lampOnMs,
                                    min: 1,
                                    max: 10000,
                                    onChanged: (v) => setState(() => _lampOnMs = v),
                                  ),
                                  const SizedBox(height: 14),
                                  _NumberField(
                                    label: 'LAMP OFF (MS)',
                                    initialValue: _lampOffMs,
                                    min: 1,
                                    max: 10000,
                                    onChanged: (v) => setState(() => _lampOffMs = v),
                                  ),
                                  const SizedBox(height: 14),
                                  _NumberField(
                                    label: 'LAMP REPEATS',
                                    initialValue: _lampRepeat,
                                    min: 1,
                                    max: 1000,
                                    onChanged: (v) => setState(() => _lampRepeat = v),
                                  ),
                                  const SizedBox(height: 14),
                                  _NumberField(
                                    label: 'DISPLAY BLINK',
                                    initialValue: _displayBlink,
                                    min: 1,
                                    max: 20,
                                    onChanged: (v) => setState(() => _displayBlink = v),
                                  ),
                                  const SizedBox(height: 18),
                                  LampBlinkPreview(
                                    onMs: _lampOnMs,
                                    offMs: _lampOffMs,
                                    repeat: _lampRepeat,
                                  ),
                                  const SizedBox(height: 18),
                                  OutlinedButton(
                                    onPressed: _sendSettings,
                                    child: const Text('CONFIRM'),
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 12),
                            _sectionCard(
                              title: '_ STATUS _',
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Container(
                                    constraints: const BoxConstraints(minHeight: 84),
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      border: Border.all(color: _panelBorder),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      _lastStatus.toUpperCase(),
                                      style: const TextStyle(color: _fg, height: 1.4),
                ),
                                  ),
                                  const SizedBox(height: 14),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton(
                                          onPressed: () => _sendCommand('dismiss'),
                                          child: const Text('DISMISS'),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: OutlinedButton(
                                          onPressed: () => _sendCommand('cancel_snooze'),
                                          child: const Text('CANCEL SNOOZE'),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
          ),
        ),
    required this.initialValue,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final int initialValue;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  @override
  Widget build(BuildContext context) {
    final valueText = widget.initialValue.toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.label.toUpperCase(),
          style: const TextStyle(color: _muted, letterSpacing: 1.2),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _StepButton(
              label: '−',
              onTap: () {
                final next = (widget.initialValue - 1).clamp(widget.min, widget.max);
                widget.onChanged(next);
              },
            ),
            Expanded(
              child: Center(
                child: Text(
                  valueText,
                  style: const TextStyle(fontSize: 30, letterSpacing: 2),
                ),
              ),
            ),
            _StepButton(
              label: '+',
              onTap: () {
                final next = (widget.initialValue + 1).clamp(widget.min, widget.max);
                widget.onChanged(next);
              },
            ),
          ],
        ),
      ],
    );
  }
}

class _InlineStepper extends StatelessWidget {
  const _InlineStepper({
    required this.label,
    required this.valueText,
    required this.onMinus,
    required this.onPlus,
  });

  final String label;
  final String valueText;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(label.toUpperCase(), style: const TextStyle(color: _muted)),
        const Spacer(),
        _StepButton(label: '−', onTap: onMinus),
        const SizedBox(width: 14),
        Text(
          valueText.toUpperCase(),
          style: const TextStyle(fontSize: 20, letterSpacing: 1.4),
        ),
        const SizedBox(width: 14),
        _StepButton(label: '+', onTap: onPlus),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        width: 36,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: _fg),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 18, color: _fg),
        ),
      ),
    );
  }
}

class LampBlinkPreview extends StatefulWidget {
  const LampBlinkPreview({
    super.key,
    required this.onMs,
    required this.offMs,
    required this.repeat,
  });

  final int onMs;
  final int offMs;
  final int repeat;

  @override
  State<LampBlinkPreview> createState() => _LampBlinkPreviewState();
}

class _LampBlinkPreviewState extends State<LampBlinkPreview> {
  Timer? _timer;
  int _phase = 0;

  bool get _isOn => _phase.isEven;
  int get _totalPhases => (widget.repeat * 2).clamp(2, 2000);

  @override
  void initState() {
    super.initState();
    _startLoop();
  }

  @override
  void didUpdateWidget(covariant LampBlinkPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onMs != widget.onMs ||
        oldWidget.offMs != widget.offMs ||
        oldWidget.repeat != widget.repeat) {
      _startLoop();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startLoop() {
    _timer?.cancel();
    _phase = 0;
    _scheduleNext();
  }

  void _scheduleNext() {
    final durationMs = (_isOn ? widget.onMs : widget.offMs).clamp(1, 10000);
    _timer = Timer(Duration(milliseconds: durationMs), () {
      if (!mounted) return;
      setState(() {
        _phase = (_phase + 1) % _totalPhases;
      });
      _scheduleNext();
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _startLoop,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: _panelBorder),
        ),
        child: Row(
          children: List.generate(24, (index) {
            final active = _isOn ? index.isEven : index.isOdd;
            return Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                height: 14,
                color: active ? _fg : _bg,
              ),
            );
          }),
        ),
      ),
    );
  }
}
*/
