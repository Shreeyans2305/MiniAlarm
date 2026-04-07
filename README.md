# Mini Alarm

Flutter mobile controller for a Raspberry Pi alarm clock over MQTT.

## Overview

This app lets you configure and control an alarm system remotely:

- Set alarm time
- Enable or disable the alarm
- Configure snooze duration
- Edit buzzer and lamp blink patterns
- Set display blink count
- Send dismiss and cancel-snooze commands
- Connect to public brokers or secure HiveMQ Cloud brokers over TLS

## MQTT topics

- Publish: `alarmclock/settings`
- Subscribe: `alarmclock/status`

## Connection settings

The app supports runtime configuration for:

- Broker URL
- Port
- Username
- Password
- TLS / SSL

## Android requirements

- Minimum SDK: 21+
- Cleartext traffic is enabled for compatibility with public brokers

## Build

Release APK:

```bash
flutter build apk --release
```

Split APKs by ABI:

```bash
flutter build apk --split-per-abi --release
```

## Run locally

```bash
flutter pub get
flutter run
```

## Notes

- HiveMQ Cloud typically uses port `8883` with TLS enabled.
- Verify credentials with an external MQTT client if connection fails.
- The app logs connection, subscription, and message activity to the console for debugging.
