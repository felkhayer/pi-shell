# pi-shell — intégration terminal pour [pi](https://github.com/earendil-works/pi-coding-agent)

Une intégration terminal pour `pi`, inspirée de goose : demandez à pi depuis votre
shell avec `@pi "question"`, capturez (opt-in) un historique de commandes **redacted**,
et injectez ce contexte dans vos sessions pi — le tout sans zle, sans wrapper de
prompt, et sans magie : un binaire POSIX, un script zsh source-able, une extension pi.

```console
$ @pi "pourquoi ce test échoue-t-il ?"
$ pi-shell history on        # opt-in : capture redacted de l'historique shell
$ pi-shell context 20        # les 20 dernières commandes de ce terminal
$ pi --pi-shell-context      # session pi avec contexte shell injecté au démarrage
```

## Architecture

```
┌────────────────────────── shell (zsh interactif) ──────────────────────────┐
│                                                                            │
│  preexec ──▶ _pi-shell-preexec (stocke la commande)                        │
│  precmd  ──▶ _pi-shell-precmd  (local rc=$? en PREMIÈRE instruction)       │
│                 │  history on uniquement                                   │
│                 ▼                                                          │
│          _pi-shell-record ──▶ _pi-shell-redact (sed -E via stdin)          │
│                 │                └▶ _pi-shell-json-escape (manuel, zsh pur)│
│                 ▼                                                          │
│  $PI_SHELL_STATE_DIR/history/<session-id>.jsonl   (0600, rétention 2000)   │
│  $PI_SHELL_STATE_DIR/sessions/<session-id>.json   (0600, écriture atomique)│
│                                                                            │
│  @pi "question" ──▶ exec pi --session-id <id> [-n NOM] [--pi-shell-context]│
│                     -p -- "question" </dev/null                            │
└──────────────────────────────────┬─────────────────────────────────────────┘
                                   │  env contrat : PI_SHELL_INTEGRATION,
                                   │  PI_SHELL_SESSION_ID, PI_SHELL_STATE_DIR, …
                                   ▼
┌──────────────────────────── extension pi ──────────────────────────────────┐
│  session_start : status bar TUI ; si --pi-shell-context + intégration      │
│                  détectée → sendMessage(customType "pi-shell/context",     │
│                  triggerTurn:false) avec les 20 dernières commandes        │
│  shell_context : outil LLM — lit l'historique (filtre cwd par défaut)      │
│  /term-setup   : affiche les instructions (n'écrit JAMAIS de fichier)      │
└────────────────────────────────────────────────────────────────────────────┘
```

Pièces :

| Chemin | Rôle |
|---|---|
| `bin/@pi` | Lanceur POSIX sh : session-id par shell, env contrat, `--` + `</dev/null` |
| `shells/zsh/pi-shell.zsh` | Hooks, historique opt-in redacted, dispatcher `pi-shell` |
| `bin/pi-shell-install` | Installateur idempotent du block `.zshrc` |
| `extensions/pi-shell/` | Extension pi : flag, outil `shell_context`, `/term-setup`, status bar |
| `test/` | Suites sandboxées T1→T4 + orchestrateur |

## Installation

```sh
./bin/pi-shell-install install && exec zsh
```

Cela ajoute un block idempotent entre `# >>> pi-shell >>>` / `# <<< pi-shell <<<`
dans `${ZDOTDIR:-$HOME}/.zshrc` (export PATH + source du script). L'extension pi
est **optionnelle** (elle ajoute le flag et l'outil) :

```sh
pi install ./extensions/pi-shell        # ou: pi -e ./extensions/pi-shell (essai)
```

`pi-shell-install status` affiche l'état ; `uninstall` retire le block
(idempotent, exit 0 même absent) ; `--print` imprime le block sans rien écrire.

**Sécurité** : l'installateur ne fait qu'ajouter/retirer son propre block dans
`.zshrc`. Rien d'autre n'est jamais touché. Relancez `install` après avoir déplacé
le repo (les chemins du block sont absolus).

## Usage

### `@pi` — depuis n'importe quel shell

```sh
@pi "explique-moi ce stacktrace"        # zsh, bash, fish… (binaire sur le PATH)
@pi -n debug "session nommée"           # nom de session pi (stocké pi-debug)
@pi -m local:off "question rapide"      # modèle + effort ponctuels (syntaxe pi : nom[:effort])
@pi --fresh "question éphémère"         # session en mémoire (--no-session)
@pi -- -flag-comme-prompt               # `--` stoppe le parsing des options
PI_SHELL_CONTEXT=1 @pi "avec contexte"  # injecte l'historique shell (extension requise)
PI_SHELL_MODEL=local:off @pi "…"        # modèle par défaut de TOUTES les invocations @pi
@pi --session-id                        # imprime l'id de session calculé, sans appeler pi
```

- Le prompt est joint avec des espaces ; le code de sortie de pi est propagé tel
  quel ; stdin est neutralisé (`</dev/null`), stdout est réservé à pi.
- **`@fichier` dans un prompt = inclusion fichier par pi** (feature `@path` de pi) :
  `@pi "corrige @src/main.ts"` inclus le fichier. Documenté, volontaire.
- Chaque invocation rouvre/crée la session pi du cwd courant (`--session-id`) :
  la continuité vient de l'id, pas d'un démon. `--fresh` en échappatoire si la
  compaction d'une longue session vous coûte trop.

### Modèle/effort par invocation — cas « modèle local rapide »

`-m MODÈLE[:effort]` (ou `PI_SHELL_MODEL`, lu **uniquement** par `@pi`) choisit le
modèle de la requête shell, avec la syntaxe native de pi (`nom`, `provider/nom`,
suffixe d'effort `:off|:minimal|…|:max`) :

```sh
# Dans ~/.zshrc (ou le bloc pi-shell) : réponses immédiates, zéro dépendance cloud
export PI_SHELL_MODEL=local:off
@pi "quel est le port du serveur ?"   # → modèle local `local`, effort off
pi                                     # → inchangé : votre defaultModel cloud
```

`PI_SHELL_MODEL` est une variable du wrapper, pas de pi : une session `pi`
interactive (ou tout autre processus) l'ignore et garde `defaultModel` /
`defaultProvider` des settings. `-m` prime sur `PI_SHELL_MODEL`. La valeur est
validée (pas d'espace, ne commence pas par `-`) ; une `PI_SHELL_MODEL` invalide
est ignorée avec un warning, une `-m` invalide sort en erreur (2).

### `pi-shell` — dispatcher (pur zsh, hors-ligne sauf `ask`)

| Sous-commande | Effet |
|---|---|
| `ask <prompt…>` | Délègue à `@pi` (flags acceptés : `-n NOM`, `-m MODÈLE`, `--fresh`, `--`) |
| `history on\|off\|status` | Capture opt-in ; `on` affiche un warning **avant** activation |
| `context [n] [--all]` | n dernières commandes redacted (défaut 10), filtrées par cwd courant |
| `status` | Session id, tty, name, cwd, history on/off, nb commandes, state dir |
| `forget [--all]` | Supprime l'historique de la session courante (ou tout le state dir) |
| `help` | Usage |

`history on` active la capture **à chaud** (les hooks sont déjà enregistrés ;
ils testent la variable à chaque commande).

### Sessions par terminal

L'id de session vaut `san(tty)-<pid du shell>-<boot-salt 8>` (ex.
`ttys003-48151-603DF12B`) :

- **par shell** : chaque terminal/window a sa session ;
- **pas de résurrection post-reboot** : le sel de boot (`kern.bootuuid` /
  `boot_id`) change au reboot ;
- `cd` ne change **pas** l'id (c'est le shell qui porte l'id), mais pi range ses
  sessions par cwd : après un `cd`, `@pi` ouvre une **nouvelle session pi** (même
  fichier d'historique shell). `pi-shell context --all` revoit les commandes
  enregistrées depuis les autres répertoires.

## Variables d'environnement

| Variable | Direction | Effet |
|---|---|---|
| `PI_SHELL_PI_BIN` | shell → `@pi` | Binaire pi à utiliser (défaut : `pi` du PATH) |
| `PI_SHELL_CONTEXT` | shell → `@pi` | `1` → ajoute `--pi-shell-context` (extension requise) |
| `PI_SHELL_MODEL` | shell → `@pi` | Modèle par défaut des invocations `@pi` (syntaxe pi : `nom`, `provider/nom[:effort]`, ex. `local:off`) ; `-m` prime ; **ignoré par `pi` hors `@pi`** |
| `PI_SHELL_SHELL_PID` | zsh → `@pi` | `$$` du shell (exporté par le script zsh) : id stable même à travers les subshells `$()` |
| `PI_SHELL_HOME` | les deux | Racine du repo (défaut : déduite de l'emplacement des scripts) |
| `PI_SHELL_STATE_DIR` | les deux | State dir (défaut : `${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell`) |
| `XDG_STATE_HOME` | les deux | Base du state dir par défaut |
| `PI_SHELL_HISTORY_ENABLED` | zsh | `1`/`0` — capture opt-in (défaut `0`) ; piloté par `pi-shell history on/off` |
| `PI_SHELL_HISTORY_MAX_ENTRIES` | zsh | Rétention par session (défaut `2000`, purge `tail -n` à l'écriture) |
| `PI_SHELL_REDACT_REGEX` | zsh | ERE sed **supplémentaire** de redaction (sans `/` ni saut de ligne dans le motif ; warning + ignorée si invalide) |
| `PI_SHELL_SESSION_NAME` | zsh → `@pi` | Nom de session par défaut ; sanitisé comme `-n` et stocké `pi-<nom>` |
| `PI_SHELL_INTEGRATION` | `@pi` → pi | `1` — marque l'intégration active (env contrat) |
| `PI_SHELL_SESSION_ID` | `@pi` → pi | Id de session (env contrat) |
| `PI_SHELL_TTY` | `@pi` → pi | tty du shell (env contrat) |
| `PI_SHELL_CWD` | `@pi` → pi | cwd au moment de l'invocation (env contrat) |

## State & sécurité de l'historique

- **Opt-in strict** : rien n'est écrit tant que `pi-shell history on` n'a pas été
  tapé (un warning sécurité s'affiche alors). Désactivation : `pi-shell history off`,
  suppression : `pi-shell forget [--all]`.
- **Permissions** : state dir `0700` (créé sous `umask 077`), fichiers `0600`,
  écriture atomique (tmp + mv) pour `sessions/*.json`.
- **Format** : `history/<sid>.jsonl` — une ligne
  `{"ts":"<ISO8601>","cwd":"…","exit":<int>,"cmd":"<redacted>"}` ;
  `sessions/<sid>.json` — `{"id","name","tty","cwd","updated"}`.
- **Redaction = heuristique NON exhaustive** (`sed -E` via stdin, jamais
  d'injection shell ; échec de sed = **fail closed**, la commande n'est pas
  enregistrée). Motifs couverts (v1) : `sk-…`, `ghp_…`, `github_pat_…`,
  `glpat-…`, `AKIA…`/`ASIA…`, `xox[baprs]-…`, `hf_…`, `npm_…`, `AIza…`,
  marqueurs `-----BEGIN…PRIVATE KEY-----…`, credentials d'URL `://user:pass@`,
  `Authorization: Bearer …`, `(password|token|secret|api[_-]?key|passwd|pwd)[= ]…`,
  `-p<secret>` collé (`mysql -pX`) et `sshpass -p X`.
- **Non couverts (connus)** : valeurs en majuscules (`TOKEN=…`), corps de clés
  PEM multi-lignes (seuls les marqueurs sont redactés), JWT, chaînes de connexion
  d'autres formats, secrets encodés en base64, tout ce qui ne ressemble pas aux
  motifs ci-dessus. **La redaction est une aide, pas une garantie.**
- **Les sessions pi elles-mêmes ne sont jamais redactionnées** : prompts/sorties
  stockés par pi dans `~/.pi/agent/sessions` sont hors périmètre. Ne capturez pas
  d'historique dans des contextes où vous collez des secrets.

## Limites connues (v1)

- **Pas de hooks bash/fish** : le binaire `@pi` marche partout (c'est le cœur),
  mais la capture d'historique et le dispatcher `pi-shell` sont zsh. Portage bash
  ci-dessous.
- **Pas de Windows** (tty/`script`/zsh supposent Unix ; macOS + Linux testés).
- `cd` = nouvelle session pi (même historique shell) — voir *Sessions*.
- `@fichier` dans un prompt = inclusion par pi (feature, pas un bug).
- Coût/latence : chaque `@pi` rouvre la session du cwd (compaction possible) →
  `--fresh` en échappatoire.
- `$PPID`/`PI_SHELL_SHELL_PID` : dans un pipeline ou un sous-shell, l'id peut
  pointer vers un autre shell — l'intégration zsh exporte `PI_SHELL_SHELL_PID`
  pour minimiser ce cas.
- Les hooks precmd/preexec ne sont pas testés en conditions interactives réelles
  par le harness (non-interactif) : les fonctions sont testées directement, les
  hooks sont des enveloppes minces (voir *Limites* du plan, acceptées en v1).
- **Parser pi 1.11.0** : un flag enregistré placé juste avant un prompt en
  avalle la valeur (`pi --pi-shell-context "prompt"` → le prompt devient la
  valeur du flag, exécution vide). Utilisez `pi -p --pi-shell-context -- "prompt"`
  (le `--` protège le prompt). `@pi` génère toujours un ordre sûr
  (flag avant `-p`, prompt après `--`).

## Désactivation

```sh
pi-shell history off          # coupe la capture (session courante)
pi-shell forget               # supprime l'historique de la session courante
pi-shell forget --all         # supprime tout le state dir
./bin/pi-shell-install uninstall   # retire le block du .zshrc
pi remove pi-shell            # désinstalle l'extension pi (si installée via pi install)
rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell"   # purge manuelle
```

## Portage bash (esquisse, même contrat)

Le contrat de données est indépendant de zsh : n'importe quel shell peut
écrire les mêmes JSONL/JSON et appeler `@pi`.

```sh
# bash — PROMPT_COMMAND + bind -x, même contrat que le hook zsh
export PI_SHELL_STATE_DIR="${PI_SHELL_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell}"
_pi_bash_record() {  # appelé depuis PROMPT_COMMAND avec le code retour
  local rc=$? cmd="$PI_BASH__PENDING_CMD"
  [ "${PI_SHELL_HISTORY_ENABLED:-0}" = 1 ] && [ -n "$cmd" ] || return 0
  # redaction via sed -E stdin (mêmes règles), JSON escaping manuel (sed/awk),
  # puis append JSONL + purge rétention — identique à _pi-shell-record.
  …
}
export PROMPT_COMMAND='_pi_bash_record'
# capture de la commande : PS0 ou bind -x '"\n": _pi_bash_preexec "$READLINE_LINE"'
```

Points d'attention : `PS0` (bash 4.4+) ou `bind -x` pour la commande en cours,
escaping JSON sans jq, et `@pi --session-id` avec un PID de shell stable
(équivalent de `PI_SHELL_SHELL_PID`).

## Tests

```sh
bash test/run.sh
```

Suites sandboxées (chaque suite crée son `mktemp -d` ; HOME/ZDOTDIR/
`PI_SHELL_STATE_DIR` n'allent jamais au vrai environnement) :

Pour T4, les credentials nécessaires sont copiées dans un agent-dir temporaire ;
aucun appel pi ne restaure le vrai `HOME`.

| Suite | Contenu |
|---|---|
| **T1** installer | install ×2 ⇒ 1 block, chemins absolus valides, source fonctionnel ; uninstall ⇒ zshrc identique octet pour octet ; uninstall ×2 ⇒ exit 0 ; `--print` sans effet de bord ; `status` |
| **T2** zsh | sourcing non-interactif + double-source no-op ; `_pi-shell-json-escape` (JSON valide via node, contrôles stripés) ; `_pi-shell-redact` (chaque motif v1 masqué, pas de faux-positif grossier sur `ls -la`, regex utilisateur + regex invalide) ; `_pi-shell-record` (on/off, champs ts/cwd/exit/cmd, multiligne, quoting, purge rétention, permissions 700/600) ; `@pi --session-id` stable + sans warning sous pty, fallback à un warning sans tty ; dispatcher complet |
| **T3** binaire `@pi` | stub `pi` journalise argv+env : contrat `--session-id <id> … -p -- "<prompt>"`, env contrat, stdin neutralisé, `-n`/`--name` sanitisé, `-m`/`PI_SHELL_MODEL` (flag, env, precedence, validation), `--fresh` ⇒ `--no-session`, `--` et prompt débutant par `-`, `@fichier` verbatim, `PI_SHELL_CONTEXT=1`, propagation du code de sortie, erreurs (pi absent, `-n` sans valeur, pas de prompt) |
| **T4** extension | `pi -e extensions/pi-shell --help` contient `--pi-shell-context` (chargement propre) ; sonde `test/fixtures/probe.ts` sur fixture JSONL (17 checks : parse, filtre cwd, limite, corruption tolérée, garde anti-traversal) + probe API (10 checks) ; **smoke modèle** : `pi -e … -p --no-session` + **test d'injection déterministe** (`--pi-shell-context` + fixture → message `pi-shell/context` vérifié dans le fichier de session sandboxé via `--session-dir`) — les deux **SKIP proprement** si `pi auth check` n'est pas `ready` (gate `--model <defaultModel>`, contournable via `PI_SHELL_SMOKE_MODEL` / `PI_SHELL_SKIP_MODEL_SMOKE=1`) |
| **T4b adversarial** | quoting et arguments vides, newlines JSONL, permissions umask 077/022, traversal session-id, simulateurs tty/boot, injection sed, installateur corrompu/multiple/ZDOTDIR/chemins avec espaces |
| **T5** | checklist E2E manuelle ci-dessous |

Le harness `zsh -f` ne déclenche ni precmd ni preexec ni zle : T2 teste donc les
fonctions directement (les hooks ne sont que des enveloppes minces).

### T5 — checklist E2E manuelle

1. `./bin/pi-shell-install install && exec zsh` — le prompt s'affiche, `@pi` résolu.
2. `@pi "réponds uniquement OK"` — réponse du modèle ; la session est persistée et réouvrable avec `pi --session <id>` depuis le même cwd.
3. `pi-shell status` — id = `<tty>-<pid>-<boot8>` ; `pi-shell history on` (warning) ; tapez `ls -la` puis `export TOKEN=…` ; `pi-shell context` — les commandes apparaissent, `TOKEN=…` redacted.
4. `pi --pi-shell-context -p "quelles commandes ai-je récemment ?"` (extension installée) — le contexte shell est dans la session.
5. `/term-setup` dans la TUI pi — instructions affichées (widget) ; `pi -e extensions/pi-shell -p "/term-setup"` — instructions sur stderr, stdout propre.
6. `cd /tmp && @pi "ok"` — nouvelle session pi, même historique shell ; `pi-shell context --all` les montre.
7. `pi-shell forget --all && ./bin/pi-shell-install uninstall` — état de départ restauré.

## Développement

- Ne jamais modifier `~/.zshrc`, `~/.pi`, `~/.pi/agent/settings.json` pendant le
  dev : tous les tests sandboxent HOME/ZDOTDIR/`PI_SHELL_STATE_DIR`.
- L'extension n'écrit **jamais** sur stdout en print mode (stdout = réservé à
  pi) ; `pi.getFlag()` n'est lu que dans `session_start`.
- Invocations pi : toujours `--` avant le prompt et `</dev/null`.

## Licence

À définir (repo interne pour l'instant).