# Association Eigen Watch

La montre utilise le contrat backend `docs/integrations/eigen-watch-pairing.md`
du dépôt `eigenvertex`. Dans Réglages, **Associer ma montre** crée une demande
sur `https://api.eigenvertex.com/v1/watch-pairing/requests` avec un challenge
PKCE S256. Le vérificateur et la demande en cours restent dans le trousseau
de la montre.

Le QR dirige vers `https://studio.eigenvertex.com/pair?code=<CODE>`.
L’utilisateur approuve la demande dans sa session Studio. La montre interroge
`POST /v1/watch-pairing/token` avec le vérificateur et conserve les jetons
propres à l’appareil dans son trousseau. Le renouvellement utilise le client
OAuth `eigen-watch` sur `POST /v1/auth/token`. La dissociation révoque les
jetons via `POST /v1/watch-pairing/revoke`.

La galerie de la maquette simule toujours l’association. Une fois la montre
associée, elle envoie ses captures à `/v1/watch/captures` avec son jeton
`eigen-watch`. Pendant l’enregistrement, la montre sauvegarde chaque segment
AAC/M4A fermé puis peut l’envoyer. Elle publie un manifeste cumulatif avec
une date de fin provisoire et transfère uniquement les segments manquants
signalés par le serveur. À l’arrêt, elle envoie le manifeste définitif, y
compris le dernier segment, puis appelle `POST …/complete`. Si le
serveur signale des segments manquants à la finalisation, la montre les
renvoie et réessaie. Pendant le traitement, elle vérifie le statut toutes
les 30 secondes environ lorsqu’elle est active. Sans projet indiqué, le
backend classe la session dans l’Inbox de Studio.
