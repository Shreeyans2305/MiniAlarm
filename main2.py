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
BUTTON2 = 22
BUTTON3 = 16
BUTTON4 = 12
BUTTON4 = 12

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

for b in [BUTTON, BUTTON2, BUTTON3, BUTTON4]:
    pi.set_mode(b, pigpio.INPUT)
    pi.set_pull_up_down(b, pigpio.PUD_UP)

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
chess_lock = threading.Lock()
chess_mode = False
chess_state = "SETUP"
chess_p1_time = 300.0
chess_p2_time = 300.0
chess_turn = 0
last_chess_tick = 0.0

last_press = {BUTTON: 0, BUTTON2: 0, BUTTON3: 0, BUTTON4: 0}

def button_callback(gpio, level, tick):
    global snoozed_until, alarm_active, chess_mode, chess_state
    global chess_p1_time, chess_p2_time, chess_turn, last_chess_tick

    now = time.time()
    if now - last_press.get(gpio, 0) < 0.3:
        return
    last_press[gpio] = now

    print(f"[BUTTON] Pressed {gpio}")

    if gpio == BUTTON:
        if alarm_active:
            with state_lock:
                snooze_delta = alarm_state.get("snooze_minutes", 5)
            snoozed_until = datetime.now() + timedelta(minutes=snooze_delta)
            alarm_active = False
            pi.write(BUZZER, 0)
            pi.write(LAMP, 0)
            publish_status("snoozed")

    elif gpio == BUTTON2:
        with chess_lock:
            if not chess_mode:
                chess_mode = True
                chess_state = "SETUP"
                chess_p1_time = 300.0
                chess_p2_time = 300.0
                chess_turn = 0
            else:
                if chess_state == "SETUP":
                    chess_state = "RUNNING"
                    chess_turn = 0
                    last_chess_tick = time.time()
                else:
                    chess_mode = False

    elif gpio == BUTTON3:
        with chess_lock:
            if chess_mode:
                if chess_state == "SETUP":
                    chess_p1_time += 60.0
                    chess_p2_time += 60.0
                elif chess_state == "RUNNING":
                    if chess_turn == 1 or chess_turn == 0:
                        current_t = time.time()
                        if chess_turn == 1:
                            chess_p1_time -= (current_t - last_chess_tick)
                        chess_turn = 2
                        last_chess_tick = current_t

    elif gpio == BUTTON4:
        with chess_lock:
            if chess_mode:
                if chess_state == "SETUP":
                    if chess_p1_time > 60.0:
                        chess_p1_time -= 60.0
                        chess_p2_time -= 60.0
                elif chess_state == "RUNNING":
                    if chess_turn == 2 or chess_turn == 0:
                        current_t = time.time()
                        if chess_turn == 2:
                            chess_p2_time -= (current_t - last_chess_tick)
                        chess_turn = 1
                        last_chess_tick = current_t

for b in [BUTTON, BUTTON2, BUTTON3, BUTTON4]:
    pi.callback(b, pigpio.FALLING_EDGE, button_callback)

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

        in_chess_mode = False
        with chess_lock:
            in_chess_mode = chess_mode
            if chess_mode and chess_state == "RUNNING":
                current_t = time.time()
                delta = current_t - last_chess_tick
                if chess_turn == 1:
                    chess_p1_time -= delta
                    if chess_p1_time < 0: chess_p1_time = 0
                elif chess_turn == 2:
                    chess_p2_time -= delta
                    if chess_p2_time < 0: chess_p2_time = 0
                last_chess_tick = current_t

            c_state = chess_state
            c_p1 = max(0, int(chess_p1_time))
            c_p2 = max(0, int(chess_p2_time))
            c_turn = chess_turn

        if in_chess_mode:
            if c_state == "SETUP":
                m1, s1 = divmod(c_p1, 60)
                lcd_write("Chess Setup", f"Time: {m1:02d}:{s1:02d}")
            else:
                m1, s1 = divmod(c_p1, 60)
                m2, s2 = divmod(c_p2, 60)
                
                p1_str = f"P1>{m1:02d}:{s1:02d}" if c_turn == 1 else f"P1 {m1:02d}:{s1:02d}"
                p2_str = f"P2>{m2:02d}:{s2:02d}" if c_turn == 2 else f"P2 {m2:02d}:{s2:02d}"
                
                if c_p1 == 0: p1_str = "P1 TIME OUT!"
                if c_p2 == 0: p2_str = "P2 TIME OUT!"

                lcd_write(p1_str.ljust(16)[:16], p2_str.ljust(16)[:16])
        else:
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

        time.sleep(0.2)

except KeyboardInterrupt:
    print("Exiting...")

finally:
    stop_alarm()
    lcd.clear()
    pi.stop()
    mqtt_client.loop_stop()
    mqtt_client.disconnect()
    GPIO.cleanup()