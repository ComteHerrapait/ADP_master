# ADP Master — extension Chrome MV3

Pointage **mon.adp.com** en un clic, temps travaillé / restant en direct, badge sur l'icône,
notifications. Aucun mot de passe stocké : la session Chrome existante est réutilisée.

## Fonctionnalités

- **Pointer en 1 clic** : gros bouton Entrée/Sortie dans la popup (prédiction automatique).
- **Temps travaillé / restant / sortie conseillée** en direct, calculés depuis l'API ADP.
- **Badge** sur l'icône : temps restant en permanence (`2h05`, `OK` quand objectif atteint).
- **Notifications** : « Objectif atteint — pointez pour sortir » avec bouton **Pointer**
  directement dans la notification ; rappel pause déjeuner 30 min après la fin de fenêtre.
- **Réglages** : cible quotidienne (défaut 7h24), pause déjeuner (défaut 45 min, fenêtre
  11:30–14:15), notifications, langue FR/EN.

## Principe auth

- La connexion est protégée par Akamai Bot Manager **uniquement sur les endpoints de login**.
  On ne la contourne pas : connexion normale sur mon.adp.com dans Chrome.
- L'extension lit les cookies `EMEASMSESSION` + `XSRF-TOKEN` (lecture seule, jamais stockés)
  et appelle l'API `POST /events/time/v1/clock.punch`.
- **Route directe** : depuis le service worker (cookies attachés par Chrome).
  **Route onglet** (fallback) : requête same-origin via un onglet mon.adp.com,
  identique à celle de la SPA. La popup affiche la route utilisée.

## Installation

1. `chrome://extensions` → Mode développeur → **Charger l'extension non empaquetée** →
   ce dossier.
2. Se connecter une fois à mon.adp.com dans Chrome.
3. Épingler l'icône, ouvrir la popup : point vert = session OK.

## Règles de calcul (héritées de l'ancienne extension, corrigées)

- Cible : 7 h 24 / jour (configurable).
- Pause déjeuner : ≥ 45 min, fenêtre 11:30–14:15 ; pause trop courte → ajustement ;
  absence de pause sur une journée complète → 45 min déduites ; demi-journées et
  après-midis seuls non pénalisés ; suggestion de sortie anticipe la pause le matin.

## Sécurité

- Aucun mot de passe, aucun cookie persisté par l'extension.
- Le pointage est envoyé à l'heure réelle du clic (tronqué à la minute par ADP).
- ⚠️ Changez votre mot de passe ADP : les traces HAR dans `../adp_front/traces/` le
  contiennent en clair. Supprimez ces fichiers.
