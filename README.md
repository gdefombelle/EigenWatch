# Eigen Watch

Ouvrir `EigenWatch.xcodeproj`, sélectionner la cible **EigenWatch** et lancer avec **⌘R**. L’app cible watchOS 11 et les versions suivantes. Les proportions suivent les deux références de la maquette (41 et 46 mm) et s’adaptent à l’espace disponible sur les autres tailles. Le format 44 mm applique des dimensions intermédiaires aux commandes. La police Inter est intégrée.

L’interface suit la langue préférée de la montre. Les catalogues Xcode couvrent le français et l’anglais, utilisé par défaut si la langue préférée est indisponible.

- **Enregistrer** lance une capture locale. **Marquer ce moment** ajoute un repère. Un appui long sur le chronomètre met l’enregistrement en pause.
- **Arrêter** affiche la progression. Toucher le titre d’une capture donne accès à l’audio et à ses repères.
- **Récentes → Réglages → Pair My Watch** ouvre la démonstration de l’association. Toucher le QR simule le scan, puis un second bouton simule l’approbation. Aucun compte n’est associé.
- **Réglages** permet d’inclure une position approximative, avec l’autorisation de watchOS.

L’enregistrement est segmenté et conserve les fichiers finalisés en cas d’interruption. L’app reprend les fichiers de l’ancien prototype et limite le stockage audio local à 128 Mo.

## Parcourir la maquette

Dans le simulateur, ouvrir **Récentes → Réglages → Galerie de la maquette**.
La galerie présente les 26 vues et variantes, ainsi que les trois scénarios
interactifs de la maquette. L’icône grille ramène à la galerie. Dans un scénario,
le bouton « … » permet de couper ou rétablir la connexion, d’avancer le
chronomètre ou de simuler une interruption.

La galerie utilise des captures et réponses d’exemple. Ses écrans de permission
n’accèdent ni au micro ni à la position. Dans l’app normale, watchOS affiche ses
propres demandes d’autorisation. La galerie est disponible en Debug, ou dans
une build de validation interne compilée avec la condition Swift
`EIGEN_DESIGN_GALLERY`.

Pour afficher directement une vue en Debug, ajouter `-eigen-screen` suivi de
son identifiant en arguments de lancement, par exemple `rec-long` ou
`scen-C`. L’argument `-eigen-design` ouvre la galerie.

## Intégration serveur

L’association réelle est accessible depuis **Récentes → Réglages → Associer ma montre**. L’envoi audio reste désactivé dans la configuration livrée. [SERVER-CONTRACT.md](SERVER-CONTRACT.md) décrit l’intégration.
