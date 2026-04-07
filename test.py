import paho.mqtt.client as mqtt
import json

import time
import threading

def heartbeat():
    while True:
        client.publish("alarmclock/status", '{"status":"alive"}')
        client.publish("alarmclock/status", '{"status":"TEST_FROM_PYTHON"}')
        time.sleep(5)



BROKER = "58bc8f6283fb4cf987a4d361f8b118f7.s1.eu.hivemq.cloud"
PORT = 8883
USERNAME = "a2121"
PASSWORD = "Pass@123"

def on_connect(client, userdata, flags, rc):
    print("Connected:", rc)
    client.subscribe("alarmclock/settings")

    # ✅ Send visible status to app
    client.publish("alarmclock/status", json.dumps({
        "status": "online",
        "device": "pi-alarm-01"
    }))

def on_message(client, userdata, msg):
    print("Received:", msg.payload.decode())

client = mqtt.Client()
client.username_pw_set(USERNAME, PASSWORD)
client.tls_set()

client.on_connect = on_connect
client.on_message = on_message

client.connect(BROKER, PORT)
threading.Thread(target=heartbeat, daemon=True).start()
client.loop_forever()