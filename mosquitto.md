# Tarif heures pleines / heures creuses via MQTT (Mosquitto)

## Principe

Le script `shelly_monitor.sh` surveille la prise Shelly branchée sur le contacteur HP/HC.
À chaque changement d'état **confirmé**, il publie l'état sur le broker MQTT **Mosquitto** qui tourne sur le Raspberry Pi.

Les autres applications n'ont pas besoin d'interroger la base de données en boucle : elles **s'abonnent** au topic et sont **prévenues instantanément** à chaque changement.

| Élément | Valeur |
|---|---|
| Broker | `localhost` (depuis le Pi) ou `<IP du Pi>` (depuis le réseau local) |
| Port | `1883` |
| Topic | `maison/tarif` |
| Valeurs | `HC` = heures creuses (prise allumée) · `HP` = heures pleines (prise éteinte) |
| Retain | Oui : un nouvel abonné reçoit immédiatement l'état actuel |
| QoS | 1 |

> L'historique des périodes reste dans MySQL (`raspi_general.shelly_power_logs`).
> MQTT sert uniquement à diffuser l'**état actuel en temps réel**.

---

## Tester en ligne de commande

Afficher l'état actuel puis chaque changement :

```bash
mosquitto_sub -h localhost -t maison/tarif -v
```

Lire l'état actuel une seule fois puis quitter :

```bash
mosquitto_sub -h localhost -t maison/tarif -C 1
```

Utilisation dans un script bash :

```bash
TARIF=$(mosquitto_sub -h localhost -t maison/tarif -C 1 -W 5)
if [ "$TARIF" = "HC" ]; then
    echo "Heures creuses : on lance le lave-linge"
fi
```

(`-W 5` : abandonne après 5 s si le broker ne répond pas.)

---

## Utilisation depuis une application

### Python (`paho-mqtt`)

```bash
pip install paho-mqtt
```

```python
import paho.mqtt.client as mqtt

def on_connect(client, userdata, flags, reason_code, properties):
    client.subscribe("maison/tarif", qos=1)

def on_message(client, userdata, msg):
    tarif = msg.payload.decode()
    if tarif == "HC":
        print("Passage en heures creuses")
    elif tarif == "HP":
        print("Passage en heures pleines")

client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2)
client.on_connect = on_connect
client.on_message = on_message
client.connect("localhost", 1883)
client.loop_forever()   # reconnexion automatique incluse
```

S'abonner dans `on_connect` garantit que l'abonnement est refait après une reconnexion.

### Node.js (`mqtt`)

```bash
npm install mqtt
```

```javascript
const mqtt = require("mqtt");
const client = mqtt.connect("mqtt://localhost:1883");

client.on("connect", () => client.subscribe("maison/tarif", { qos: 1 }));

client.on("message", (topic, payload) => {
  const tarif = payload.toString();   // "HC" ou "HP"
  console.log(`Tarif actuel : ${tarif}`);
});
```

### Autres outils

- **Home Assistant** : intégration MQTT, puis un capteur `sensor` sur le topic `maison/tarif`.
- **Node-RED** : nœud `mqtt in` sur `maison/tarif`.
- Il existe une bibliothèque MQTT pour quasiment tous les langages (PHP, Go, Java, C…).

---

## Bonnes pratiques

- **Ne publiez pas** sur `maison/tarif` depuis une application : seul `shelly_monitor.sh` (ou un basculement manuel) doit écrire dessus.
- **Comparez exactement** les valeurs `HC` et `HP`. Prévoyez un cas « inconnu » si le message est vide ou si aucun message n'a été reçu.
- Le changement est publié avec **jusqu'à environ 1 minute de délai** lors d'une coupure : c'est voulu, le script confirme la coupure sur plusieurs cycles pour éviter les faux négatifs.

---

## Basculement manuel

Lors d'un basculement manuel du contacteur, en plus de la saisie en base, publier l'état :

```bash
mosquitto_pub -h localhost -t maison/tarif -m HP -r -q 1   # ou -m HC
```

Le `-r` est indispensable : sans lui, la valeur retenue par le broker resterait l'ancienne.

---

## Accès depuis une autre machine du réseau

Par défaut, Mosquitto n'accepte que les connexions locales. Pour l'ouvrir au réseau local, créez `/etc/mosquitto/conf.d/local.conf` :

```
listener 1883
allow_anonymous true
```

puis :

```bash
sudo systemctl restart mosquitto
```

Pour plus de sécurité, utilisez un mot de passe plutôt que l'accès anonyme :

```bash
sudo mosquitto_passwd -c /etc/mosquitto/passwd monuser
```

```
listener 1883
allow_anonymous false
password_file /etc/mosquitto/passwd
```

Les clients ajoutent alors `-u monuser -P motdepasse` (ou l'équivalent dans leur bibliothèque), et il faut renseigner `MQTT_USER` / `MQTT_PASS` dans `shelly_monitor.sh`.

⚠️ N'exposez jamais le port 1883 sur Internet.

---

## Dépannage

| Symptôme | Vérification |
|---|---|
| Aucun message reçu | `systemctl status mosquitto` |
| Le broker tourne mais rien sur le topic | Vérifier que `shelly_monitor.sh` tourne et consulter ses logs `[MQTT]` |
| Connexion refusée depuis une autre machine | Configuration `listener` ci-dessus et pare-feu |
| Valeur incorrecte après un basculement manuel | Republier avec `mosquitto_pub ... -r` |
