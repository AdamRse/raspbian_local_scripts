#!/bin/bash

# ==========================================
# CONFIGURATION
# ==========================================
SHELLY_IP="192.168.1.3"      # IP fixe de la Shelly Plug M Gen3
PING_INTERVAL=20             # Intervalle en secondes entre chaque vérification
DB_NAME="raspi_general"
DB_TABLE="shelly_power_logs"
# ==========================================

# Fonction pour exécuter des requêtes MySQL sans authentification explicite
run_mysql() {
    mysql -N -B -D "$DB_NAME" -e "$1"
}

# Fonction pour pinger la prise (retourne 0 si joignable, 1 sinon)
check_shelly() {
    ping -c 1 -W 2 "$SHELLY_IP" > /dev/null 2>&1
    return $?
}

echo "--- Démarrage du moniteur Shelly ($SHELLY_IP) ---"

# --- ÉTAPE DE SYNCHRONISATION AU DÉMARRAGE (Gestion des coupures / redémarrages du Pi) ---
if check_shelly; then
    SHELLY_ONLINE=true
else
    SHELLY_ONLINE=false
fi

# Récupérer l'ID de la dernière session non fermée (end_time IS NULL) s'il y en a une
OPEN_SESSION_ID=$(run_mysql "SELECT id FROM $DB_TABLE WHERE end_time IS NULL ORDER BY start_time DESC LIMIT 1;")

if [ "$SHELLY_ONLINE" = true ]; then
    if [ -z "$OPEN_SESSION_ID" ]; then
        # Cas : La prise est sous tension, mais aucun cycle n'était ouvert (ex: elle s'est allumée pendant que le Pi était éteint)
        echo "[INIT] Prise allumée détectée. Ouverture d'un nouveau cycle."
        run_mysql "INSERT INTO $DB_TABLE (start_time) VALUES (NOW());"
    else
        # Cas : La prise est sous tension et un cycle est déjà ouvert (ex: le Pi a redémarré pendant les heures creuses)
        echo "[INIT] Prise allumée et cycle déjà ouvert (ID: $OPEN_SESSION_ID). Reprise du suivi."
    fi
else
    if [ -n "$OPEN_SESSION_ID" ]; then
        # Cas : La prise est hors tension, mais un cycle était resté ouvert (ex: le Pi a coupé/redémarré ou le courant a sauté pendant que la prise était allumée)
        echo "[INIT] Prise hors tension, mais un ancien cycle était ouvert (ID: $OPEN_SESSION_ID). Fermeture du cycle."
        run_mysql "UPDATE $DB_TABLE SET end_time = NOW() WHERE id = $OPEN_SESSION_ID;"
    else
        # Cas : Tout est propre, la prise est éteinte et aucun cycle n'est ouvert
        echo "[INIT] Prise hors tension et aucun cycle ouvert. En attente..."
    fi
fi

# --- BOUCLE PRINCIPALE 24h/24 ---
while true; do
    sleep "$PING_INTERVAL"

    if check_shelly; then
        CURRENT_ONLINE=true
    else
        CURRENT_ONLINE=false
    fi

    # Transition : Passage de HORS TENSION (OFF) à SOUS TENSION (ON)
    if [ "$SHELLY_ONLINE" = false ] && [ "$CURRENT_ONLINE" = true ]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Prise allumée -> Insertion début de cycle."
        run_mysql "INSERT INTO $DB_TABLE (start_time) VALUES (NOW());"
        SHELLY_ONLINE=true
    fi

    # Transition : Passage de SOUS TENSION (ON) à HORS TENSION (OFF)
    if [ "$SHELLY_ONLINE" = true ] && [ "$CURRENT_ONLINE" = false ]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Prise éteinte -> Clôture du cycle."
        run_mysql "UPDATE $DB_TABLE SET end_time = NOW() WHERE end_time IS NULL;"
        SHELLY_ONLINE=false
    fi
done
