# Tether — Architecture

Ce fichier résume la colonne vertébrale d'architecture. La version complète, avec la justification de chaque décision (AD-1 à AD-20), se trouve dans [`_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md`](_bmad-output/initiative-tether-v1/arch-spine-tether-v1/arch-spine-tether-v1.md). La version anglaise de référence est [`ARCHITECTURE_EN.md`](ARCHITECTURE_EN.md).

Statut : brouillon (2026-12-01). Il attend la décision du propriétaire sur l'amendement de l'OKR-1 (voir Points ouverts).

## Vue d'ensemble

Tether est un système client/hôte local, sans aucun serveur intermédiaire.

- **`tetherd`** est un LaunchAgent par utilisateur, embarqué dans l'app macOS. C'est l'unique source de vérité : il possède les sessions PTY, l'état des agents, les approbations, l'appairage et les notifications push.
- **Les clients :**
  - l'interface de l'app macOS, reliée par un socket Unix ;
  - l'app iOS/iPadOS, reliée en TCP avec TLS 1.3 mutuel, sur le LAN ou via Tailscale.
- **Un seul protocole :** tous les clients parlent le même protocole, TSP.

```mermaid
flowchart TB
    subgraph Mac["Mac (un utilisateur)"]
        MacApp["Tether.app (interface macOS, client)"]
        D["tetherd (LaunchAgent, SMAppService)"]
        CC["Claude Code / Codex / shell dans des PTY"]
        MacApp -- "TSP sur socket Unix (0600, même uid)" --> D
        D -- "forkpty + execve" --> CC
        CC -- "hooks command : curl sur le socket des hooks (0600, même uid)" --> D
    end
    iOS["Tether iOS / iPadOS (client)"] -- "TSP sur TCP + TLS 1.3 mutuel (LAN / Tailscale)" --> D
    D -- "HTTP/2 + JWT ES256 (alerte sans contenu)" --> APNs["Apple APNs"]
    APNs --> iOS
```

## Modules

Toute la logique vit dans des paquets SwiftPM locaux, ce qui permet de la tester avec `swift test`. XcodeGen (`project.yml`) génère le projet Xcode, et ce projet généré n'est pas versionné.

| Module | Plateformes | Responsabilité |
|---|---|---|
| `TetherCore` | iOS, macOS | Modèles du domaine, identifiants, codec des trames TSP, calcul des séquences et du tampon circulaire, automate d'états des approbations, primitives crypto. Aucune entrée/sortie. |
| `TetherTransport` | iOS, macOS | Connexion tramée Network.framework, TLS mutuel avec épinglage SPKI, identités, Bonjour, socket Unix |
| `TetherHost` | macOS | PTY, `SessionActor`, tampon circulaire et journal, écran sans affichage (SwiftTerm), serveur TSP, `ApprovalBroker`, écouteur de hooks (swift-nio, socket Unix), APNs, appairage, installeurs, assertion d'alimentation |
| `TetherClient` | iOS, macOS | `HostConnection` : connexion, reprise, reconnexion, appairage côté client |
| `TetherUI` | iOS, macOS | Protocole `TerminalSurface` et son adaptateur SwiftTerm ; vues partagées du cockpit et des approbations |
| `TetherMac` / `tetherd` / `TetheriOS` / `TetherRemote` | apps | Coquilles fines. `TetherRemote` (« Tether Remote ») est un client Mac d'hôtes distants, sans hôte à lui : appairage par lien collé, hôtes en groupes dans la barre latérale avec leurs sessions en onglets (statut, dernier événement, marque d'attention), terminaux en direct dans des panneaux divisés sur plusieurs fenêtres (modèle pur `PaneLayout` / `PaneWorkspace` de TetherUI, restauré au lancement), panneau de notifications avec la carte d'approbation partagée, notifications locales, et New Session / Restart / Delete via les types partagés de TetherUI `SessionCommand`, `NewSessionModel` et `FolderBrowserModel`. Plus tard : `TetherNotificationService` (push chiffré) |

Les dépendances vont dans un seul sens : apps → `TetherUI` / `TetherClient` / `TetherHost` → `TetherTransport` → `TetherCore`. Seuls les deux adaptateurs de terminal importent SwiftTerm.

## Décisions clés

| Id | Décision |
|---|---|
| AD-1, AD-2 | Monorepo avec XcodeGen et des paquets SwiftPM locaux. Mode de langage Swift 6.4 avec concurrence stricte ; les avertissements sont traités comme des erreurs. |
| AD-3 | Un seul démon possède tout l'état. L'interface Mac est un client TSP sur socket Unix (vérification de l'uid), et non un service XPC. |
| AD-4 | **En v1, les PTY ne survivent pas à un redémarrage du démon.** Les sessions survivent à la déconnexion d'un client, à la veille et au changement de réseau. Une mise à jour de l'app ne redémarre jamais le démon tant que des sessions tournent. Un processus gardien par session, avec passage de descripteurs, viendra plus tard. |
| AD-5 | Transport : une connexion TCP + TLS 1.3 par appareil. Bonjour `_tether._tcp`, plus les adresses LAN (IPv4 et IPv6 stable), Tailscale et MagicDNS mémorisées, essayées en parallèle ; l'hôte envoie ses adresses actuelles dans chaque `Welcome` et l'appareil met à jour celles qu'il a mémorisées. Ni QUIC, ni mosh, ni SSH. |
| AD-6 | Tramage TSP v1 : `u32 longueur · u16 type · charge utile`. Les trames de contrôle sont en JSON ; les trames de données sont binaires (`sessionID · u64 seq · octets`, 64 Kio au plus). `Hello`/`Welcome` négocient la version, les champs inconnus sont ignorés, et l'hôte accepte les versions N et N−1. La file d'envoi a trois voies prioritaires : contrôle/approbations, saisie, volume. Un hôte ignore les types de message qu'il ne connaît pas : les requêtes optionnelles (`SessionRemove`, `SessionRestart`, derrière Supprimer et Relancer sur l'iPhone) ne partent donc que si `Welcome.features` les liste ; `session.create` conditionne de même Nouvelle session sur l'iPhone (un échec de lancement devient alors un `session.launch_failed` non fatal, et les dossiers relatifs à `~` sont développés sur l'hôte) ; `folder.list` conditionne son sélecteur de dossier (`FolderList` → `FolderListing`, noms des sous-dossiers d'un chemin de l'hôte, traité hors de la boucle de lecture, `folder.unreadable` non fatal). Spécification canonique (codes de type, champs, codes d'erreur) : [`docs/protocol/tsp-v1.md`](docs/protocol/tsp-v1.md). |
| AD-7 | La reprise fonctionne comme dans Eternal Terminal : un décalage en octets sur 64 bits par session, un tampon circulaire de 8 Mio, un instantané de secours tiré d'un terminal sans affichage, et une déduplication des frappes par appareil. |
| AD-8 | La taille du terminal appartient au client actif le plus récent. |
| AD-9 | Identités P-256 auto-signées, avec épinglage mutuel des SPKI. Le QR code d'appairage contient le SPKI, les adresses et un code à usage unique valable 5 minutes. La preuve HMAC est liée aux deux SPKI. Les appareils sont révocables depuis le Mac. En cas d'échec : TLS-PSK. |
| AD-10 | Hooks `command` de Claude Code (`PermissionRequest` et les événements de session) qui sortent en 0 sans rien faire hors d'une session Tether, et sinon envoient la requête à `tetherd` avec `curl --unix-socket` sur `<dossier de données>/hooks.sock` (swift-nio, mode 0600 dans le dossier de données en 0700, uid du pair vérifié), authentifiés par un jeton bearer et `X-Tether-Session`. Aucun port TCP : un autre processus local ne peut pas le prendre en premier. Le démon répond immédiatement « pas de décision » quand la session est inconnue ou qu'aucun appareil ne peut répondre. Il ne bloque jamais en cas d'échec, et un socket impossible à lier laisse tourner les écouteurs TSP et les PTY. Contrat : [`docs/contracts/hook-api-v1.md`](docs/contracts/hook-api-v1.md). |
| AD-11 | Le push part du Mac directement vers APNs ; la clé `.p8` reste dans le trousseau. En v1, les alertes ne contiennent rien et n'ont **pas d'actions Approuver/Refuser** : la décision se prend dans l'app. Les charges chiffrées, la NSE et les actions de notification viendront plus tard. |
| AD-12 | L'état des agents est calculé uniquement sur l'hôte, à partir d'un seul modèle normalisé, `AgentEvent`. |
| AD-13 | La persistance repose sur des fichiers JSON et un journal d'historique dans `~/Library/Application Support/Tether/`. Les secrets restent uniquement dans le trousseau. Pas de base de données. Contrat de l'arborescence : [`docs/contracts/host-storage.md`](docs/contracts/host-storage.md). |
| AD-13b | Chaque app cliente a son propre stockage, passé sous forme d'une valeur `ClientStorage`. `.shared` (iPhone/iPad) correspond au conteneur App Group et aux services de trousseau `fr.lauriat.tether.identity` / `.hosts`. `.remote()` (Tether Remote) correspond à `~/Library/Application Support/fr.lauriat.tether.remote/` et à `fr.lauriat.tether.remote.identity` / `.hosts`, sans App Group ni entitlements. Sur un Mac non sandboxé, les valeurs partagées par défaut désigneraient le dossier `Application Support/Tether` et le service de trousseau de tetherd lui-même : Remote ne les utilise donc jamais. |
| AD-13c | L'attention de Tether Remote (`AttentionModel`, TetherUI) se déduit de l'état courant des liens, jamais des `Event` rejoués : un élément par carte d'approbation ouverte (clé `request_id`) et un par session en Waiting for input, ou en Needs approval sans carte (clé session et début de l'épisode, pour qu'une session qui attend de nouveau redevienne non lue). Un ensemble « lu » efface la marque de l'onglet et l'anneau du panneau ; lire, c'est donner le focus (choisir la session, la fenêtre qui devient active sur elle, une touche ou un clic dans son panneau). Une carte qui arrive pour un Needs approval déjà montré prolonge le même élément, et un Needs approval laissé par une approbation répondue ici ou ailleurs n'est pas un élément. Notifications locales uniquement quand l'app n'est pas active ; elles nomment l'agent, la session et l'hôte, jamais la requête. Le compteur de la barre d'outils ne compte que les approbations en attente. |
| AD-13d | Les fenêtres et panneaux de Tether Remote sont un modèle pur et Codable dans TetherUI (`PaneLayout` : un arbre de divisions avec une fraction bornée à 0,15–0,85 et un panneau qui a le focus ; `PaneWorkspace` : les fenêtres dans l'ordre d'ouverture), enregistré dans `layout.json` de `ClientStorage.remote().directory` à chaque changement et chargé (normalisé : aucune session en double, aucun focus orphelin) au lancement ; un fichier illisible donne une seule fenêtre vide. Un panneau ne stocke que `{host_id, session_id}`, résolu par le lien de l'hôte, et une session s'affiche dans un seul panneau au plus, toutes fenêtres confondues, car `RemoteHostLink` garde un terminal par identifiant de session : la choisir ailleurs donne le focus à ce panneau et met sa fenêtre au premier plan. La session d'un panneau n'est partie que si son hôte est en direct et ne la liste pas (ou si l'hôte n'est plus appairé) ; jusque-là, le panneau attend (« Connecting to {host}… »). Fermer un panneau ou une fenêtre ne fait que détacher son terminal. Quitter garde toutes les fenêtres ; fermer une fenêtre la supprime, sauf la dernière (la fermer quitte l'app), gardée telle quelle ; ⌘W sur le seul panneau d'une fenêtre vide ce panneau avant de fermer la fenêtre. Les fenêtres sont un `WindowGroup(for: UUID.self)` avec la restauration de SwiftUI désactivée, leur cadre gardé par l'enregistrement automatique de `NSWindow` par identifiant de fenêtre. `Scripts/release-remote.sh` compile, signe (Developer ID, runtime renforcé), empaquette et notarise le DMG. |
| AD-14 | Acteurs : un par session, un par connexion, un courtier d'approbations (la première réponse valide l'emporte), un service de push, un magasin d'appairage. L'interface tourne sur `@MainActor`. |
| AD-15 | SwiftTerm 1.99.4 en version exacte, derrière `TerminalSurface` (côté client) et `ScreenModel` (côté hôte). |
| AD-16 | Licence MIT. Une vérification en CI n'accepte que des dépendances MIT, Apache-2.0 ou de la famille BSD. |
| AD-17 | Le Mac est empêché de se mettre en veille d'inactivité seulement tant qu'un agent travaille ou attend une approbation. |
| AD-18 | Les installeurs de réglages fusionnent avec le fichier existant. Ils sont idempotents et réversibles, et sauvegardent le fichier avant de le modifier. |
| AD-19 | Aucune destination sortante en dehors des pairs appairés et d'APNs. |
| AD-20 | Tests : `swift test` pour chaque paquet ; `xcodebuild` pour l'app macOS et le simulateur iOS ; un script d'endurance pour l'OKR-1 ; une capture réseau de 24 h pour l'OKR-5. |

## Pile technique (vérifiée le 2026-12-01)

| Outil / bibliothèque | Version |
|---|---|
| Xcode | 27.1 |
| Swift | 6.4 |
| XcodeGen | 2.46.0 |
| Cibles | iOS 27, macOS 27 |
| SwiftTerm | 1.99.4 (version exacte) |
| swift-certificates | 1.21.2 |
| swift-nio | 2.105.2 (démon uniquement) |

## Points ouverts

- **Amendement de l'OKR-1.** AD-4 contredit l'étape « démon redémarré ×3 » du test d'endurance. La proposition est de retirer cette étape de la mesure de survie v1 et de vérifier à la place que les sessions se terminent proprement en conservant leur historique.
- **Prototypes à mener en E01 et E03 :**
  - construire un `SecIdentity` à partir d'une clé générée, pour le TLS mutuel ;
  - ce que fait Claude Code quand un hook dépasse son délai ;
  - ce que fait Claude Code d'une réponse 2xx vide.
- **Valeurs provisoires :** le préfixe de bundle `fr.lauriat.tether` et le port 7341 (TSP). Les hooks n'utilisent
  plus de port TCP (AD-10) ; 7342 sert à reconnaître les anciennes entrées de hooks que l'installeur remplace, et `tetherd` le tient (en répondant « pas de décision ») seulement tant que les réglages de Claude Code les contiennent (`hook-api-v1.md` §2, fenêtre de mise à jour).

- **Présence de l'app Mac.** Tether.app est `LSUIElement` : un service de barre des menus. `DockPresence` passe la politique d'activation en `.regular` tant qu'une fenêtre titrée (hors panneau) est visible ou réduite, et revient en `.accessory` à la fermeture de la dernière. `LoginItemModel` enregistre `SMAppService.mainApp` une seule fois, au premier lancement depuis un dossier Applications (jamais depuis DerivedData) ; tetherd garde son propre agent de lancement.
