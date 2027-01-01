# Contribuir a Chipmunk

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <strong>Español</strong> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">Todos los idiomas</a></p>

Gracias por tu interés en Chipmunk — un espacio de trabajo de IA que prioriza
lo local para macOS, con una app complementaria para iPhone en desarrollo. Esta
guía explica cómo configurar una compilación local, ejecutar las
comprobaciones del proyecto y llevar un cambio desde una idea hasta un pull
request fusionado.

Chipmunk se desarrolla de forma independiente y su app de macOS está
disponible como vista previa pública para la evaluación de proyectos de
confianza, no como una versión de producción validada. Quienes contribuyen
por primera vez deben esperar una base de código que sigue evolucionando y valorar los
cambios pequeños y bien verificados por encima de las reescrituras grandes.

## Formas de contribuir

- **Informa de un problema reproducible** con la [plantilla de informe de
  errores](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Propón una función o mejora** en un issue que describa la motivación, el
  comportamiento esperado y cómo lo verificarías.
- **Mejora la documentación** en `docs/`, la [guía del
  usuario](../../../docs/User-guide.md) o el [README](README.md).
- **Corrige o implementa código** en la app nativa, el núcleo compartido, la
  app complementaria para iPhone o el prototipo Node/web preservado.

Antes de empezar un trabajo sustancial, revisa los issues existentes para
evitar duplicados y consulta el [alcance actual y la validación
pendiente](../../../docs/Mac-roadmap-status.md) y el [registro de progreso y
verificación](../../../V1_PROGRESS.md) para que tu cambio apunte a la hoja de
ruta actual en lugar de a un área que ya haya cambiado.

## Requisitos previos

La configuración de desarrollo probada para la app de macOS es:

- Un **Mac con Apple silicon** con **Xcode completo seleccionado** (la
  cadena de herramientas de Swift, el simulador y `xcodebuild` proceden de Xcode, no únicamente de las Command Line Tools).
- **macOS 13.0** como objetivo mínimo de despliegue de la app. Las funciones
  individuales tienen requisitos más altos de sistema operativo, hardware o
  conexión; por ejemplo, Apple Intelligence requiere un Mac compatible con
  macOS 26 o posterior.
- **Node.js 20 o posterior** para ejecutar o probar el prototipo original
  Node/web.
- **Python 3** solo para herramientas opcionales, como la descarga del
  entorno de ejecución de Python aislado y los scripts del manifiesto de entradas de
  compilación.

Las compilaciones de la aplicación para Windows y Linux no forman parte de la
configuración verificada actual. El núcleo compartido (consulta la
[Arquitectura](#visión-general-de-la-arquitectura)) está organizado para que un
futuro núcleo compartido de C++ o Rust pueda situarse junto a él o
reemplazar el núcleo Swift actual sin tocar la interfaz.

## Configuración local

Clona el repositorio de la organización y compila desde la raíz del
repositorio:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Luego ejecuta la app:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Un perfil nuevo que reúna los requisitos selecciona automáticamente el modelo gratuito de
Apple en el dispositivo cuando está disponible, sin servidor, clave de API,
cuenta ni recurso automático a la nube. Para empezar con una biblioteca desechable en
lugar de la tuya real (cierra primero cualquier proceso de Chipmunk
existente):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

El modo temporal separa los datos de la app; no es un sandbox del sistema
operativo.

## Comandos de compilación, ejecución y pruebas

Todos los comandos siguientes se ejecutan desde la raíz del repositorio.

### App nativa de macOS

```bash
# Compila el paquete Swift y ejecuta las pruebas unitarias. Omitir las
# comparaciones de fixtures de diseño coincide con los comandos documentados
# en la guía del usuario y la guía de versiones.
swift build
swift test --skip ZZDesignCompareTests

# La pasada de cualificación local usada antes del trabajo de versión.
# Añade --help para el diseño nativo opcional y los fixtures de toolchain.
bash Tools/qualify-local.sh

# Compila el bundle .app con firma ad-hoc y ábrelo.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Algunos casos de streaming en `ChatViewModelOrchestrationTests` son
sensibles al tiempo: en una ejecución de verificación para esta guía
registraron fallos de "time out waiting" con la ejecución paralela de pruebas
predeterminada, mientras que las 58 pruebas de la misma suite se superaron con
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`. Si ves
varios fallos por tiempo de espera agotado en esa suite, vuelve a ejecutarla en serie
antes de tratarlos como regresiones.

El candidato de versión optimizado implica pasos opcionales adicionales:
descargar el entorno de ejecución de Python de versión fijada (`python3
Tools/IsolatedRunner/prepare-runtime.py --fetch`), compilar con
`make-app.sh release --candidate` y las comprobaciones de
`Tools/verify-candidate.sh`. Dependen de la plataforma y de la cadena de herramientas; el
[inicio rápido del README](README.md#inicio-rápido) y la [guía de
versiones para Mac](../../../docs/Mac-release.md) documentan la secuencia
completa.

### App acompañante para iPhone (opcional)

La app complementaria es un proyecto de Xcode aparte. Compílala sin firmar y
ejecuta sus pruebas del simulador:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Sustituye el nombre de dispositivo y el SO de un simulador instalado si es necesario.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Consulta [Phone/README.md](../../../Phone/README.md) para más detalles. La
instalación física, la firma y el emparejamiento con dispositivos reales
siguen siendo pasos aparte aprobados por el propietario.

### Prototipo Node/web (opcional)

El prototipo original está archivado en `Legacy/prototype/` y aún se prueba desde allí:

```bash
cd Legacy/prototype
npm start   # ejecuta el host loopback (node src/host.js)
npm test    # ejecuta node --test tests/
```

Las notas de pruebas del prototipo están en la [guía del
usuario](../../../docs/User-guide.md#original-nodeweb-prototype).

### Integración continua

En este repositorio no hay integración continua de pago: la verificación se ejecuta
localmente y se evitan los flujos de trabajo que generarían costes por ejecutores de GitHub alojados y de pago. Ejecuta las comprobaciones relevantes en tu máquina y
indica cuáles se completaron correctamente.

## Visión general de la arquitectura

- **`Sources/ChipmunkCore/`** — lógica independiente de la plataforma:
  modelos, el catálogo local de modelos, el almacén de sesiones y los
  contratos de inferencia. Hoy es un objetivo de biblioteca SwiftUI; diseñado
  para que un núcleo compartido (C++ o Rust, aún una decisión abierta) pueda
  situarse junto a él o reemplazarlo sin tocar la interfaz.
- **`Sources/ChipmunkApp/`** — solo la interfaz de macOS en SwiftUI, más los
  recursos de la app.
- **`tests/ChipmunkCoreTests/`** y **`tests/ChipmunkAppTests/`** — pruebas
  unitarias de la lógica del núcleo y de la orquestación del modelo de vista a
  través del `ChatViewModel`, `SessionStoring` y `OMLXClient` reales.
- **`Phone/`** — el proyecto de Xcode de la app complementaria para iPhone con
  sus propias pruebas de contrato y conjuntos de prueba visuales bajo `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  el prototipo original Node/web de Stage-0, archivado deliberadamente. Sus
  archivos y comportamiento informan la migración; no los borres ni los
  reemplaces sin discutir el plan.
- **`Tools/`** — scripts de compilación, firma, cualificación y verificación
  (shell y Python), incluidos `make-app.sh`, `qualify-local.sh` y
  `verify-candidate.sh`.
- **`docs/`** — guías y registros: la [guía del
  usuario](../../../docs/User-guide.md), [versiones y
  rollback](../../../docs/Mac-release.md), [estado de la hoja de
  ruta](../../../docs/Mac-roadmap-status.md), [Python
  aislado](../../../docs/Isolated-Python.md) y más.
- **`.github/ISSUE_TEMPLATE/`** — la [plantilla de informe de
  errores](../../../.github/ISSUE_TEMPLATE/bug_report.md).

El paquete se compila con Swift Package Manager (no un `.xcodeproj` hecho a
mano) para que la app se compile de forma desatendida con `swift build` y
`swift test`.

## Convenciones de código

- **Cambios pequeños y revisables.** Un cambio significativo por pull
  request, con entradas y criterios de aceptación claros. Haz commits con
  frecuencia en la rama de funcionalidad en lugar de producir un solo commit
  grande.
- **Mantén la interfaz de plataforma separada de la lógica compartida.** La
  lógica nueva que no depende de SwiftUI pertenece a `ChipmunkCore`; mantén
  `ChipmunkApp` centrada en la interfaz.
- **Respeta el estilo del código existente.** Los archivos Swift usan la nomenclatura y
  la organización existentes de su área; el prototipo Node conserva su estilo
  de módulo ECMAScript sin adornos. Los mensajes de commit son resúmenes
  imperativos cortos, por ejemplo "Fix workspace navigation" o "Add the Chip
  local chat prototype".
- **Añade o actualiza pruebas con los cambios de comportamiento.** Las
  pruebas del núcleo y del view-model están bajo `tests/`; la acompañante
  tiene sus propias pruebas bajo `Phone/Tests/`. Prueba mediante el flujo
  normal del usuario cuando sea práctico.
- **Mantén los datos fuera del repositorio.** Nunca hagas commit de
  transcripciones de sesiones, datos de chat personales, secretos, archivos
  de modelos ni copias de seguridad de la biblioteca. Los directorios
  `/data/` en tiempo de ejecución, `.build/` y `node_modules/` están
  ignorados por Git.
- **Elimina los datos sensibles de las evidencias.** En issues y comentarios, elimina nombres, rutas,
  direcciones de correo, información de cuentas, credenciales, códigos de
  emparejamiento y detalles privados del repositorio. Usa texto inventado y
  un proyecto desechable siempre que sea posible.
- **Reporta con honestidad.** No afirmes que una prueba, una compilación o
  una verificación pasó a menos que se haya ejecutado y pasado; nombra las
  comprobaciones que realmente ejecutaste y las que quedan sin verificar.

## Flujo de trabajo de ramas y pull requests

Todos los cambios llegan a `main` mediante pull requests: el ruleset
**Protect Main** del repositorio requiere un PR para cada cambio en la rama
predeterminada y bloquea el borrado de ramas y los force pushes allí.

1. **Abre o encuentra un issue.** Los informes de errores usan la
   [plantilla de informe de
   errores](../../../.github/ISSUE_TEMPLATE/bug_report.md); las propuestas de
   función pueden ser issues simples que describan la motivación, el
   comportamiento esperado y la verificación.
2. **Crea una rama con un nombre claro** a partir de `main`, como
   `local-chat`, `session-menu` o `fix-streaming`. No trabajes directamente
   sobre `main`.
3. **Haz commits pequeños y significativos**, inspeccionando cada diff
   preparado y ejecutando localmente las comprobaciones relevantes
   (`swift test`, `npm test` o los scripts de herramientas que tocaste).
4. **Abre un pull request** contra `main` describiendo el cambio, la
   verificación que ejecutaste y cualquier limitación restante. Referencia el
   issue con una palabra clave de cierre como `Fixes #123` cuando el PR lo
   resuelve por completo; el issue se cierra solo cuando la referencia llega
   a la rama predeterminada.
5. **Revisión.** El propietario revisa y fusiona los PRs en `main`. Los
   pushes a una rama aprobada después del primero son de rutina; los force
   pushes necesitan aprobación explícita. Sigue respondiendo a los
   comentarios de revisión en los hilos relevantes.

## Informe de seguridad y privacidad

Chipmunk mantiene los datos personales en local: no hay credenciales,
transcripciones ni códigos de emparejamiento en issues públicos, commits o
fixtures de pruebas. Para posibles problemas de seguridad o privacidad,
contacta al propietario en privado (como sugiere la [plantilla de informe de
errores](../../../.github/ISSUE_TEMPLATE/bug_report.md)) en lugar de abrir un
issue totalmente público con los detalles.

## Contribuciones de IA

Las herramientas de IA pueden ayudar con el desarrollo. Cuando contribuyas
con un asistente de IA:

- **Verifica todo lo que afirma el asistente.** Ejecuta la compilación, las
  pruebas y el flujo del usuario, y reporta los resultados reales en la
  descripción del PR.
- **Mantén los cambios revisables.** Pide piezas pequeñas con entradas y
  criterios de aceptación claros en lugar de una sola generación grande.
- **Atribución.** Las contribuciones de IA se reconocen mediante crédito de
  coautoría solo cuando el mantenedor lo solicita explícitamente; quienes
  contribuyen no deben añadir crédito de coautoría de forma predeterminada.
  Consulta la sección [Atribución del
  desarrollo](README.md#atribución-del-desarrollo) del README para
  la declaración completa.

## Licencia

Al contribuir, aceptas que tus contribuciones queden bajo la [Licencia
MIT](../../../LICENSE), la misma licencia que el proyecto.

## Dónde ir después

- [README](README.md) — funciones, inicio rápido, modelos y
  privacidad.
- [Guía del usuario](../../../docs/User-guide.md) — el uso cotidiano,
  incluido el prototipo original.
- [Estado de la hoja de ruta de Mac](../../../docs/Mac-roadmap-status.md) —
  el alcance actual y la validación pendiente.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — el registro de desarrollo y
  verificación.
- [Notas de versión](../../../docs/Release-notes-1.0.0.md) — el alcance de
  la preview 1.0.0.

<sub>Traducido del commit fuente en inglés <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; los documentos en inglés son canónicos.</sub>
