# Association Eigen Watch

L’écran de démonstration affiche un QR qui encode `https://studio.eigenvertex.com/pair?code=<CODE>`. Le code est affiché sous le QR par groupes de trois. En démonstration, aucun code n’est enregistré côté serveur et aucune information d’identification n’est créée.

Pour l’intégration réelle, valider le contrat côté backend avant le raccordement. Le backend émettra un code court, éphémère et à usage unique. La montre conservera son vérificateur PKCE dans le trousseau, demandera une association avec le challenge S256 et échangera le vérificateur après approbation contre des identifiants révocables propres à l’appareil.

Les routes web envisagées figurent dans `eigenvertex-app/src/lib/server/watch-pairing.ts`. Le code de transport présent dans le projet est expérimental et son format doit être aligné sur le contrat validé avant d’activer l’intégration.
