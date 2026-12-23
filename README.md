# Nzela
1. Poussez ce dossier sur GitHub (branche main). Actions > Build APK > téléchargez l'artefact nzela-apk (app-release.apk).
2. Signalements partagés : créez un projet Firebase, activez Firestore, mettez firestoreProjectId et firebaseApiKey dans lib/config.dart.
   Règles Firestore (test) : collection reports en lecture/écriture ouvertes. Sécurisez avant le lancement public.
3. Itinéraires : OSRM public (sans trafic en direct). Les bouchons signalés des 2 dernières heures ajoutent une pénalité de temps aux itinéraires qui passent à moins de 150 m.
