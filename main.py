import pigpio
import time
import json
import threading
from datetime import datetime, timedelta
import paho.mqtt.client as mqtt
import RPi.GPIO as GPIO
from RPLCD.gpio import CharLCD

# ─────────────────────────────────────────
# GPIO PINS (YOUR BOARD)
# ─────────────────────────────────────────
BUZZER = 18
LAMP   = 17
BUTTON = 27

LCD_RS = 26
LCD_EN = 19
LCD_D4 = 13
LCD_D5 = 6
LCD_D6 = 5
LCD_D7 = 11

# ─────────────────────────────────────────
# MQTT CONFIG
# ─────────────────────────────────────────
MQTT_BROKER    = "58bc8f6283fb4cf987a4d361f8b118f7.s1.eu.hivemq.cloud"
MQTT_PORT      = 8883
MQTT_USERNAME  = "a2121"
MQTT_PASSWORD  = "Pass@123"
MQTT_TOPIC_SUB = "alarmclock/settings"
MQTT_TOPIC_PUB = "alarmclock/status"

# ─────────────────────────────────────────
# STATE
# ─────────────────────────────────────────
alarm_state = {
    "enabled": True, "hour": 10, "minute": 59,
    "snooze_minutes": 5, "buzz_on_ms": 200, "buzz_off_ms": 200, "buzz_repeat": 10,
    "lamp_on_ms": 500, "lamp_off_ms": 500, "lamp_repeat": 20, "display_blink": 5
}
alarm_active = False
last_trigger_minute = None
snoozed_until = None

state_lock = threading.Lock()
lcd_lock = threading.Lock()

# ─────────────────────────────────────────
# INIT GPIO + LCD
# ─────────────────────────────────────────
GPIO.setwarnings(False)
GPIO.setmode(GPIO.BCM)

lcd = CharLCD(
    pin_rs=LCD_RS,
    pin_e=LCD_EN,
    pins_data=[LCD_D4, LCD_D5, LCD_D6, LCD_D7],
    numbering_mode=GPIO.BCM
)

lcd.clear()
lcd.write_string("Alarm Clock")
time.sleep(2)
lcd.clear()

# ─────────────────────────────────────────
# INIT pigpio
# ─────────────────────────────────────────
pi = pigpio.pi()
if not pi.connected:
    raise RuntimeError("Run: sudo pigpiod")

for pin in [BUZZER, LAMP]:
    pi.set_mode(pin, pigpio.OUTPUT)
    pi.write(pin, 0)

pi.set_mode(BUTTON, pigpio.INPUT)
pi.set_pull_up_down(BUTTON, pigpio.PUD_UP)

# ─────────────────────────────────────────
# LCD FUNCTIONS
# ─────────────────────────────────────────
def lcd_write(line1="", line2=""):
    with lcd_lock:
        lcd.cursor_pos = (0, 0)
        lcd.write_string(line1.ljust(16)[:16])
        lcd.cursor_pos = (1, 0)
        lcd.write_string(line2.ljust(16)[:16])

def show_clock(h, m, s):
    with state_lock:
        status = "ON" if alarm_state["enabled"] else "OFF"
        alarm_time = f"{alarm_state['hour']:02d}:{alarm_state['minute']:02d}"

    if snoozed_until:
        lcd_write(f"{h:02d}:{m:02d}:{s:02d}", "Snoozed...")
    else:
        lcd_write(f"{h:02d}:{m:02d}:{s:02d}", f"Alarm {alarm_time} {status}")

def show_alarm():
    lcd_write("!!! ALARM !!!", "Press KEY1")

# ─────────────────────────────────────────
# BUZZER + LAMP
# ─────────────────────────────────────────
def _buzz_loop():
    with state_lock:
        repeats = alarm_state.get("buzz_repeat", 10)
        on_s = alarm_state.get("buzz_on_ms", 200) / 1000.0
        off_s = alarm_state.get("buzz_off_ms", 200) / 1000.0
    while alarm_active:
        for _ in range(repeats):
            if not alarm_active: return
            pi.write(BUZZER, 1)
            time.sleep(on_s)
            if not alarm_active: return
            pi.write(BUZZER, 0)
            time.sleep(off_s)
        if alarm_active:
            time.sleep(1.0)

def _lamp_loop():
    with state_lock:
        repeats = alarm_state.get("lamp_repeat", 20)
        on_s = alarm_state.get("lamp_on_ms", 500) / 1000.0
        off_s = alarm_state.get("lamp_off_ms", 500) / 1000.0
    while alarm_active:
        for _ in range(repeats):
            if not alarm_active: return
            pi.write(LAMP, 1)
            time.sleep(on_s)
            if not alarm_active: return
            pi.write(LAMP, 0)
            time.sleep(off_s)
        if alarm_active:
            time.sleep(1.0)

# ─────────────────────────────────────────
# ALARM CONTROL
# ─────────────────────────────────────────
def publish_status(status):
    try:
        mqtt_client.publish(MQTT_TOPIC_PUB, json.dumps({"status": status}))
    except:
        pass

def start_alarm():
    global alarm_active
    if alarm_active:
        return

    alarm_active = True
    threading.Thread(target=_buzz_loop, daemon=True).start()
    threading.Thread(target=_lamp_loop, daemon=True).start()

    show_alarm()
    publish_status("triggered")
    print("[ALARM] Triggered")

def stop_alarm():
    global alarm_active, snoozed_until
    alarm_active = False
    snoozed_until = None
    pi.write(BUZZER, 0)
    pi.write(LAMP, 0)
    print("[ALARM] Stopped")

# ─────────────────────────────────────────
# BUTTON (INTERRUPT + DEBOUNCE)
# ─────────────────────────────────────────
last_press_time = 0

def button_callback(gpio, level, tick):
    global last_press_time, snoozed_until, alarm_active

    if time.time() - last_press_time < 0.3:
        return

    last_press_time = time.time()

    print("[BUTTON] Pressed")

    if alarm_active:
        with state_lock:
            snooze_delta = alarm_state.get("snooze_minutes", 5)
        snoozed_until = datetime.now() + timedelta(minutes=snooze_delta)
        alarm_active = False
        pi.write(BUZZER, 0)
        pi.write(LAMP, 0)
        publish_status("snoozed")

pi.callback(BUTTON, pigpio.FALLING_EDGE, button_callback)

# ─────────────────────────────────────────
# MQTT
# ─────────────────────────────────────────
def on_connect(client, userdata, flags, rc):
    if rc == 0:
        print("[MQTT] Connected")
        client.subscribe(MQTT_TOPIC_SUB)
        publish_status("online")

def on_message(client, userdata, msg):
    global alarm_state
    try:
        data = json.loads(msg.payload.decode())
    except:
        return

    cmd = data.get("command")
    if cmd == "dismiss":
        stop_alarm()
        publish_status("dismissed_remotely")
        return
    elif cmd == "cancel_snooze":
        global snoozed_until
        if snoozed_until:
            snoozed_until = None
            publish_status("snooze_canceled")
        return

    with state_lock:
        for key in (
            "hour", "minute", "enabled", "snooze_minutes",
            "buzz_on_ms", "buzz_off_ms", "buzz_repeat",
            "lamp_on_ms", "lamp_off_ms", "lamp_repeat", "display_blink"
        ):
            if key in data:
                alarm_state[key] = data[key]

mqtt_client = mqtt.Client()
mqtt_client.username_pw_set(MQTT_USERNAME, MQTT_PASSWORD)
mqtt_client.tls_set()
mqtt_client.on_connect = on_connect
mqtt_client.on_message = on_message
mqtt_client.connect_async(MQTT_BROKER, MQTT_PORT)
mqtt_client.loop_start()

# ─────────────────────────────────────────
# MAIN LOOP
# ─────────────────────────────────────────
print("[SYSTEM] Running LCD Alarm Clock")

try:
    while True:
        now = datetime.now()
        h, m, s = now.hour, now.minute, now.second
        current_minute = (h, m)

        if not alarm_active:
            show_clock(h, m, s)
        else:
            with state_lock:
                blink_interval = alarm_state.get("display_blink", 5)
            # blink_interval meaning e.g. every X loops we toggle text, or we can just blink every second roughly
            if s % 2 == 0:
                show_alarm()
            else:
                lcd_write(" "*16, " "*16)

        with state_lock:
            alarm_minute = (alarm_state["hour"], alarm_state["minute"])
            should_trigger = (
                alarm_state["enabled"]
                and not alarm_active
                and current_minute == alarm_minute
                and last_trigger_minute != current_minute
            )

        # Check auto-snooze trigger
        if snoozed_until and now >= snoozed_until:
            snoozed_until = None
            should_trigger = True

        if should_trigger:
            last_trigger_minute = current_minute
            start_alarm()

        if current_minute != alarm_minute and not snoozed_until:
            last_trigger_minute = None

        time.sleep(1)

except KeyboardInterrupt:
    print("Exiting...")

finally:
    stop_alarm()
    lcd.clear()
    pi.stop()
    mqtt_client.loop_stop()
    mqtt_client.disconnect()
    GPIO.cleanup()