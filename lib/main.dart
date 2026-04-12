import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

const String _defaultBroker = '58bc8f6283fb4cf987a4d361f8b118f7.s1.eu.hivemq.cloud';
const int _defaultPort = 8883;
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
  String _username = 'a2121';
  String _password = 'Pass@123';
  bool _useTls = true;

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

    client.port = _port;
    client.secure = _useTls;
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
