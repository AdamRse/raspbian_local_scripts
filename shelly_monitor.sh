#!/bin/bash

# ==========================================
# CONFIGURATION
# ==========================================
SHELLY_IP="192.168.1.3"      # IP fixe de la Shelly Plug M Gen3
PING_INTERVAL=20             # Intervalle en secondes entre chaque vérification
PING_RETRIES=3               # Nombre de pings tentés avant de déclarer un cycle en échec
PING_RETRY_DELAY=2           # Délai (s) entre deux tentatives de ping
OFF_CONFIRM_CYCLES=3         # Nombre de cycles consécutifs en échec avant de considérer la prise éteinte
DB_NAME="raspi_general"
DB_TABLE="shelly_power_logs"
MQTT_HOST="localhost"        # Broker Mosquitto
MQTT_PORT=1883
MQTT_TOPIC="maison/tarif"    # Valeurs publiées : HC (prise allumée) / HP (prise éteinte)
MQTT_USER=""                 # Laisser vide si le broker est anonyme
MQTT_PASS=""
# ==========================================

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

# Publie l'état sur MQTT en message "retained" (les nouveaux abonnés reçoivent la dernière valeur)
# $1 = HC ou HP
publish_state() {
    local args=(-h "$MQTT_HOST" -p "$MQTT_PORT" -t "$MQTT_TOPIC" -m "$1" -r -q 1)
    [ -n "$MQTT_USER" ] && args+=(-u "$MQTT_USER" -P "$MQTT_PASS")
    if ! mosquitto_pub "${args[@]}"; then
        log "[MQTT] Échec de publication de l'état $1 sur $MQTT_TOPIC"
    fi
}

# Exécute une requête MySQL sans authentification explicite
run_mysql() {
    mysql -N -B -D "$DB_NAME" -e "$1"
}

# Pingue la prise avec plusieurs tentatives (retourne 0 dès qu'une réussit, 1 sinon)
check_shelly() {
    local i
    for (( i = 1; i <= PING_RETRIES; i++ )); do
        if ping -c 1 -W 2 "$SHELLY_IP" > /dev/null 2>&1; then
            return 0
        fi
        (( i < PING_RETRIES )) && sleep "$PING_RETRY_DELAY"
    done
    return 1
}

# Confirme que la prise est réellement éteinte : il faut OFF_CONFIRM_CYCLES échecs
# consécutifs (le premier vient d'avoir lieu), espacés de PING_INTERVAL.
confirm_offline() {
    local n
    for (( n = 2; n <= OFF_CONFIRM_CYCLES; n++ )); do
        sleep "$PING_INTERVAL"
        if check_shelly; then
            return 1   # La prise répond à nouveau : c'était un faux négatif
        fi
    done
    return 0
}

log "--- Démarrage du moniteur Shelly ($SHELLY_IP) ---"

# --- SYNCHRONISATION AU DÉMARRAGE ---
if check_shelly; then
    SHELLY_ONLINE=true
else
    # Évite de fermer un cycle ouvert sur un simple ping raté au démarrage
    FIRST_FAIL=$(date '+%Y-%m-%d %H:%M:%S')
    if confirm_offline; then
        SHELLY_ONLINE=false
    else
        SHELLY_ONLINE=true
    fi
fi

OPEN_SESSION_ID=$(run_mysql "SELECT id FROM $DB_TABLE WHERE end_time IS NULL ORDER BY start_time DESC LIMIT 1;")

if [ "$SHELLY_ONLINE" = true ]; then
    if [ -z "$OPEN_SESSION_ID" ]; then
        log "[INIT] Prise allumée détectée. Ouverture d'un nouveau cycle."
        run_mysql "INSERT INTO $DB_TABLE (start_time) VALUES (NOW());"
    else
        log "[INIT] Prise allumée et cycle déjà ouvert (ID: $OPEN_SESSION_ID). Reprise du suivi."
    fi
else
    if [ -n "$OPEN_SESSION_ID" ]; then
        log "[INIT] Prise hors tension, ancien cycle ouvert (ID: $OPEN_SESSION_ID). Fermeture du cycle."
        run_mysql "UPDATE $DB_TABLE SET end_time = NOW() WHERE id = $OPEN_SESSION_ID;"
    else
        log "[INIT] Prise hors tension et aucun cycle ouvert. En attente..."
    fi
fi

# Publication de l'état initial
if [ "$SHELLY_ONLINE" = true ]; then
    publish_state HC
else
    publish_state HP
fi

# --- BOUCLE PRINCIPALE 24h/24 ---
while true; do
    sleep "$PING_INTERVAL"

    if check_shelly; then
        # Transition OFF -> ON
        if [ "$SHELLY_ONLINE" = false ]; then
            log "Prise allumée -> Insertion début de cycle."
            run_mysql "INSERT INTO $DB_TABLE (start_time) VALUES (NOW());"
            publish_state HC
            SHELLY_ONLINE=true
        fi
    else
        # Transition ON -> OFF, seulement après confirmation
        if [ "$SHELLY_ONLINE" = true ]; then
            FIRST_FAIL=$(date '+%Y-%m-%d %H:%M:%S')
            log "Prise injoignable, vérification en cours (${OFF_CONFIRM_CYCLES} cycles)..."
            if confirm_offline; then
                log "Prise éteinte (confirmé) -> Clôture du cycle à $FIRST_FAIL."
                run_mysql "UPDATE $DB_TABLE SET end_time = '$FIRST_FAIL' WHERE end_time IS NULL;"
                publish_state HP
                SHELLY_ONLINE=false
            else
                log "Faux négatif : la prise répond à nouveau, cycle conservé."
            fi
        fi
    fi
done
