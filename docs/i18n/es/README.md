<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Icono de la app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Tus modelos. Tu espacio de trabajo. Tus decisiones.</strong></p>

<p align="center">Un espacio de trabajo de IA que prioriza lo local para macOS, con una app acompañante para iPhone en desarrollo.</p>

<p align="center">
  <a href="#inicio-rápido">Inicio rápido</a> ·
  <a href="#espacio-de-trabajo">Funciones</a> ·
  <a href="#modelos">Modelos</a> ·
  <a href="../../../docs/User-guide.md">Guía del usuario</a> ·
  <a href="#estado-del-proyecto">Estado del proyecto</a> ·
  <a href="CONTRIBUTING.md">Contribuir</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <strong>Español</strong> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Índice</a></p>

Chipmunk reúne las conversaciones cotidianas, los asistentes personales, los
documentos y la programación con aprobación previa en una sola app nativa. Usa
un modelo en tu Mac, mantén tu trabajo organizado en local y continúa desde
un dispositivo emparejado cuando tu host esté disponible. Tú eliges a qué
archivos, cuentas y operaciones puede acceder el asistente.

> **Estado del desarrollo:** macOS 1.0.0 (100) está disponible como New Year
> Preview en GitHub para la evaluación de proyectos de confianza operada por
> su propietario. No es una versión de producción cualificada para clientes
> ni notariada. La app acompañante para iPhone cuenta con verificación en el
> simulador y builds sin firmar; la instalación y el emparejamiento con un
> dispositivo real aún requieren cualificación.

## Inicio rápido

### macOS

¿Ya tienes una app de Mac compilada? Ábrela. Un perfil nuevo elegible
selecciona automáticamente el modelo gratuito de Apple en el dispositivo
cuando está disponible, sin servidor, clave de API, cuenta ni respaldo en la
nube. Si no está disponible, Chipmunk explica el motivo y ofrece una
configuración explícita de servidor local; navegar por chats, artifacts y
archivos del proyecto sigue disponible sin modelo.

Compilar desde el código fuente requiere Xcode completo seleccionado y un Mac
con Apple silicon para el paquete local probado. El destino mínimo de
despliegue de la app es macOS 13.0; funciones individuales tienen requisitos
de sistema operativo, hardware o conexión.

Desde la raíz del repositorio:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Para compilar y verificar el candidato local optimizado (incluido el worker
opcional de Python restringido por separado):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

El diagnóstico de inicio local abre un perfil desechable contra un stream
loopback sintético, incluyendo historial guardado y tokens reportados. No
consulta un modelo ni una cuenta real de proveedor. Usa
`bash Tools/qualify-local.sh --help` para el diseño nativo opcional y los
fixtures de toolchain local.

El runtime de Python fijado se obtiene en el paso de compilación explícito,
no durante el uso de la aplicación. Un candidato empaquetado no requiere
instalar Python para las comprobaciones aisladas. La app ordinaria también
puede compilarse sin esa caché opcional.

Empieza con una biblioteca desechable (cierra primero cualquier proceso de
Chipmunk existente):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

El modo temporal separa los datos de la app; **no** es un sandbox del
sistema operativo. La [comprobación aislada de Python](../../../docs/Isolated-Python.md)
opcional es un worker aparte restringido por App Sandbox, disponible solo en
una build que incluye el runtime verificado. Ejecuta un unittest síncrono
revisado explícitamente en una copia desechable. Nunca escribe en el proyecto
original ni recurre a una comprobación de confianza ordinaria. Las otras
ejecuciones del proyecto conservan los permisos normales del Mac.

Para la instalación, el rollback y los sistemas compatibles, lee la
[guía de versiones para Mac](../../../docs/Mac-release.md). La vista previa
pública se ofrece como ZIP con su suma de comprobación correspondiente, no
como un instalador notariado.

### Instalar una versión de GitHub

Descarga el ZIP de la vista previa actual y su suma SHA-256 correspondiente
desde la [página oficial de GitHub Releases](https://github.com/ChipmunkLabs/chipmunk/releases).
El paquete probado para Mac es Apple silicon (arm64); macOS 13.0 es su
destino de despliegue, no una garantía de que cada función funcione en ese
sistema. Apple Intelligence requiere un Mac elegible con macOS 26 o
posterior. Preferiblemente una versión **firmada con Developer ID y notariada
por Apple**.

En un Mac, verifica el archivo contra la suma de comprobación de la misma
versión (por ejemplo, en Terminal dentro de Descargas, ejecuta
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, sustituyendo el ejemplo por el
nombre del archivo de suma descargado). No instales si los valores difieren.
Haz doble clic en el ZIP verificado para extraerlo y luego mueve el bundle
completo `Chipmunk.app` a Applications. Si reemplazas una compilación
anterior, cierra Chipmunk, haz una copia de seguridad de tu biblioteca y
conserva una copia de la app anterior antes de abrir la nueva.

Una vista previa local o de la comunidad claramente etiquetada puede tener
firma ad-hoc en lugar de notariación de Apple. macOS puede advertir que no
puede verificar al desarrollador. Una suma de comprobación correspondiente
verifica la descarga contra la suma publicada; por sí sola no establece la
confianza en su editor.

Solo si confías en el origen y has verificado la descarga, intenta abrir la
app y luego sigue las [instrucciones de aprobación por app de
Apple](https://support.apple.com/en-us/102445) en **System Settings → Privacy
& Security → Open Anyway** si esa opción está disponible. Esto es opcional,
no es necesario para compilaciones notariadas, y no convierte la app en de
confianza para Apple. No desactives Gatekeeper ni anules una advertencia de
malware. Si tienes dudas, compila desde el código fuente o espera una versión
notariada.

Settings → Help & shortcuts incluye un botón opcional **Check for updates**.
Solo busca la última versión estable pública en GitHub cuando haces clic;
nunca descarga ni ejecuta una actualización y no usa tus credenciales de
GitHub. Las versiones de vista previa/prerelease no forman parte de esta
comprobación de versión estable; revisa la página de Releases manualmente
para las vistas previas. Las versiones públicas siguen separadas de los
candidatos de revisión local. Los mantenedores pueden usar la [guía de firma
de versiones](../../../docs/Release-signing.md) para la compilación
notariada por Apple aparte y el flujo de trabajo opcional protegido de
GitHub.

### App acompañante para iPhone

Abre [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) en Xcode.
Para pruebas en el simulador y una compilación genérica de iOS sin firmar,
sigue la [guía de la app acompañante para iPhone](../../../Phone/README.md).
La instalación real en iPhone, la firma y el emparejamiento con dispositivos
privados siguen siendo pasos aparte aprobados por el propietario.

## Espacio de trabajo

Consulta la [revisión de funciones y versiones del escritorio
nativo](../../../docs/Desktop-product-research.md) para referencias de diseño
y vistas previas de interfaz sintéticas, y el [sprint de producto
integrado](../../../docs/Sustained-product-sprint.md) para capturas nativas
más nuevas y el alcance de verificación.

| Funcionalidad | Lo que puedes hacer |
| --- | --- |
| Chat | Transmite respuestas, elige el contexto local exacto, ramifica desde un turno guardado, marca mensajes, cambia de chat con el teclado, abre ventanas de referencia de solo lectura, recupera borradores y agrupa Projects dentro de Sections. |
| Chip | Un asistente personal con modos de chat, coaching, cuestionario y lluvia de ideas. Los hilos guardados permanecen separados por proveedor. |
| MiniChips | Trabaja con compañeras/os con nombre en salas compartidas o mensajes directos. Revisa de forma independiente en secuencia o usa explícitamente lotes paralelos acotados en una API local compatible, luego sintetiza y guarda informes de tarea con atribución. |
| Code | Busca archivos/símbolos indexados, inspecciona commits locales de Git y diffs exactos, elabora un plan explícito y revisado de varios archivos fuente, recupera la configuración de una Guided coding task, previsualiza ediciones y aprueba ejecuciones de comprobación con nombre con evidencia real de salida y pruebas observadas. |
| Code Review | Inspecciona diffs locales y de pull requests de GitHub, compara revisiones, toma notas a nivel de línea y solicita una revisión con el modelo local. |
| Artifacts | Edición nativa dividida fuente/vista previa, Find y esquema local, revisiones de texto seleccionado revisadas, filtros de proyecto/etiqueta y enlaces de artifacts relacionados, memos con respaldo de fuente y revisión de citas, progreso de checklist, edición acotada de tablas Markdown/CSV, historial de versiones y texto, PDF estilo impresión, exportaciones portátiles de un solo artifact o paquetes verificados de varios artifacts. |
| Schedule | Crea rutinas personales revisadas con fuentes locales, zonas horarias y horas de silencio, inspecciona la bandeja de entrada, pausa opcionalmente las ejecuciones automáticas o activa notificaciones genéricas de resultados de macOS. |
| Activity | Abre desde una sola página local los destinos de revisiones pendientes, tareas, resultados y recibos locales recientes, o revisa un resumen seleccionado para una copia, un borrador de Artifact o de Chip. |
| Device Link | Emparea explícitamente un Mac o iPhone, explora la actividad en vivo y los diffs exactos ofrecidos, compara borradores, comparte explícitamente texto completado y guardado, y usa lecturas en caché acotadas de solo memoria. Coding Monitor y las concesiones de solo lectura completa y de control son aparte. |
| Menu bar, Scratchpad y Desktop Chip | Abre atajos del espacio de trabajo, consulta el estado del modelo, el uso local y la actividad pendiente redactada, edita texto seleccionado del Scratchpad, opcionalmente dicta en el dispositivo y usa un compañero flotante. |
| Stats | Solicitudes reales, tokens de entrada/salida reportados por el proveedor cuando están disponibles, uso por ruta, totales móviles de 24 horas/7 días y un tope opcional de solicitudes a nivel de app con el instante del siguiente espacio disponible. |
| Almacenamiento y copias de seguridad | Mide el almacenamiento categorizado, previsualiza la limpieza de resultados de lectura antiguos elegibles o versiones intermedias de Artifacts, y copia de seguridad o restaura una biblioteca local. Sin borrado automático. |

**Atajos cotidianos:** `⌘N` inicia un chat, `⌘F` busca texto en la
conversación actual, `⌘G` y `⇧⌘G` se mueven entre coincidencias, `⌘K` abre
comandos, `⌥⌘J` cambia de chat y `⌥⌘F` busca en el espacio de trabajo local
guardado entre chats, artifacts, conversaciones de Chip del proveedor
actual, salas de MiniChips y schedule. Usa el botón de archivo o `@file` para
previsualizar texto, texto de PDF extraído localmente u OCR de imagen en el
dispositivo antes de insertar una referencia. Solo se inserta el texto
revisado; el documento/imagen original nunca se sube implícitamente. Las
rutas de nube basadas en clave compatibles ofrecen aparte previsualización
exacta de imagen y revisión de subida de un solo uso. Los binarios se
normalizan y no se conservan en el historial del chat. Usa `@` para
seleccionar referencias o compañeras/os revisados y `/` para acciones o
plantillas de prompt. Abre **Saved prompts** (icono de marcador) en chat o
MiniChips para crear y reutilizar tus propios flujos de trabajo de relleno,
previsualiza el texto rellenado e insértalo sin enviarlo. En un chat de
proyecto, el icono de nota abre un resumen por proyecto; usa el botón de
revisión de contexto para incluir explícitamente esa revisión exacta en una
respuesta local. La revisión en la nube tiene un control de resumen aparte
sin marcar. Los envíos ordinarios y los vinculados no lo incluyen
automáticamente.

Elige y reordena herramientas opcionales en **Settings → Sidebar** o
**More → Customize sidebar**. El menú More normal contiene solo herramientas
ocultas y la acción de personalización.

Abre Settings con `⌘,`. **General** guarda tu atajo de envío preferido,
instrucciones de respuesta predeterminadas opcionales, tamaño de texto, ancho
de lectura, comportamiento de inicio y seguimiento de respuestas en vivo.
**Local models** incluye un buscador explícito de catálogo de servidores solo
loopback; **Cloud models** gestiona rutas de API opcionales; **Usage &
limits** muestra el uso real registrado y el tope opcional de solicitudes
local. **Privacy & access** enlaza directamente con las concesiones de
plugins, los dispositivos emparejados y los schedules, mientras que
**Data & backup** gestiona las ubicaciones de la biblioteca y la
recuperación. El panel de la Menu bar ofrece acciones rápidas del espacio de
trabajo, un resumen seguro del estado del modelo, el uso reciente, ajustes
directos del modelo cuando se necesita configuración o reconexión, y
controles para mostrar/ocultar Desktop Chip. Elige un color de acento
personalizado en **Settings → Appearance**, o importa/exporta un archivo
`.chiptheme` acotado y de solo datos con vista previa de contraste
claro/oscuro. En **Menu bar & Chip**, selecciona el mascota clásico Pixel, el
Plush Chip de cuerpo completo o importa hasta ocho imágenes personales
PNG/JPEG en tu biblioteca local. Las selecciones de Pixel existentes se
conservan. Las imágenes personales usan movimiento suave y marcadores de
estado.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Plush Chip de cuerpo completo original en doce poses de actividad" />
  <br /><sub>Estados de actividad del Plush Chip desde el renderizador nativo.</sub>
</p>

Organiza **Sections → Projects → chats** en la barra lateral. Crea una
sección y luego crea o mueve proyectos hacia ella; los proyectos sin sección
permanecen dentro del área de Sections. Los chats independientes pueden
pertenecer directamente a una sección. Los chats fijados o archivados tienen
prioridad de visualización. Eliminar una sección nunca borra sus proyectos,
conversaciones, borradores, enlaces de carpeta ni política de permisos.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats mostrando conteos de solicitudes de ejemplo, tokens y un tope de uso móvil opcional" />
  <br /><sub>Stats en modo oscuro, con uso de ejemplo sintético.</sub>
</p>

Stats incluye un gráfico de actividad móvil accesible para intentos
registrados y resultados completados, en lugar de una cuota de cuenta de
proveedor inferida.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Gráfico nativo de actividad de uso móvil mostrando intentos completados y otros registrados" />
  <br /><sub>Actividad de uso nativa real con intentos registrados sintéticos.</sub>
</p>

**Data &amp; backup → Optimize library storage** previsualiza resultados de
schedule antiguos elegibles y revisiones intermedias de artifacts. Cada
categoría tiene una confirmación separada; los chats actuales, artifacts,
archivos de proyecto, credenciales y copias de seguridad en otras ubicaciones
no se borran con esta función.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Revisión nativa de optimización de almacenamiento de la biblioteca con resultados exactos de schedule antiguos elegibles y opciones de revisión de artifacts" />
  <br /><sub>Revisión de almacenamiento local real con registros sintéticos desechables.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Settings de Chipmunk con búsqueda y categorías de espacio de trabajo, modelos, privacidad y biblioteca" />
  <br /><sub>Settings: las preferencias comunes están disponibles en un solo lugar.</sub>
</p>

Consulta la [guía del usuario del espacio de
trabajo](../../../docs/User-guide.md#workspace) para controles, atajos,
funciones individuales y limitaciones.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Búsqueda unificada del espacio de trabajo local con resultados de documentos y tareas sintéticos" />
  <br /><sub>La búsqueda del espacio de trabajo se ejecuta en privado y no usa ninguna llamada a modelo.</sub>
</p>

**Notas personales de Chip:** preferencias locales opcionales escritas por su
propietario por proveedor seleccionado. Revisa/edita las notas e inclúyelas
explícitamente en una próxima respuesta del Mac; sin minería de memoria
automática, sin compartir entre proveedores ni concesión a dispositivos
remotos.

### Team review de MiniChips

Usa **Team review** en la sala de MiniChips para elegir varios colaboradores
independientes y, opcionalmente, un sintetizador final aparte. Cada uno
recibe el mismo resumen sin influirse por informes anteriores; el sintetizador
luego combina las contribuciones completadas e identifica desacuerdos o
verificación pendiente. Revisa el plan de destinatarios antes de enviar, detén
o reanuda el trabajo sin terminar y guarda un informe de tarea con atribución
en Artifacts. Las rutas HTTP locales pueden ejecutar explícitamente dos o
tres solicitudes independientes a la vez; el servidor compatible puede
encolarlas. Apple Intelligence usa ejecución serial. Un lote parcial nunca se
reejecuta ni sintetiza informes incompletos automáticamente. Un reintento
verifica la ruta y el perfil paralelos originales.

Los traspasos secuenciales ordinarios y las conversaciones privadas con
compañeras/os siguen disponibles. Para revisiones de equipo estructuradas, el
reintento conserva los perfiles y modelos de turno originales. Si el rol, las
instrucciones o el modelo resuelto de un compañero sin terminar cambió,
restaura esas elecciones o inicia una nueva revisión. El traspaso secuencial
ordinario puede usar los perfiles/modelos actuales para el trabajo sin
terminar, así que inspecciona la atribución del informe antes de comparar
ejecuciones. [Guía del flujo de trabajo de MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Sala de equipo MiniChips con tres compañeras/os seleccionados, un plan de revisión independiente y una tarea de borrador" />
  <br /><sub>Plan de revisión de MiniChips con texto de tarea sintético y etiquetas del modelo local.</sub>
</p>

### Programar con evidencia

Prueba **Code** (⌘6) desde un chat nuevo. **Create practice project…** ofrece
dos pequeños desafíos de Python. Elige **Count pages**, revisa cada archivo
en una carpeta temporal y luego elige **Review guided repair**. Once
registros en páginas de cinco deberían necesitar tres páginas. Inspecciona la
línea base para ver dónde el código original pierde uno.

Para tu propia carpeta de confianza, abre **More → Code → Guided coding
task**.

1. Elige el proyecto, los archivos existentes relevantes y una comprobación
   con nombre admitida.
2. Revisa el comando exacto y aprueba una ejecución de línea base.
3. Redacta cambios o permite que el modelo local proponga reemplazos usando
   solo tus instantáneas de fuente revisadas y el extracto real de salida de
   pruebas.
4. Revisa cada diff. Para propuestas de Python elegibles, **Test a copy…** te
   permite ejecutar un unittest protegido en el worker restringido incluido
   antes de escribir. Puedes volver al editor o aplicar la edición
   explícitamente.
5. Aprueba aparte la ejecución de verificación. Inspecciona el estado de
   salida real y si el runner reportó pruebas ejecutadas. Cero pruebas
   coincidentes o un conteo de salida sin confirmar no es una comprobación
   con nombre verificada. Si falla, hay hasta tres rondas de reparación
   controladas por el propietario cuando la evidencia lo respalda.

**Save checkpoint… → Minimal JSON** registra conteos de archivos y resultados
observados sin comandos, rutas, logs, objetivos ni texto del proyecto.
**Preview receipt…** muestra el mismo resumen que puede leer sin conexión la
app acompañante para iPhone. La exportación describe una ejecución pasada y
no lleva autoridad para ejecutar, editar o emparejar.

Los ajustes específicos de Code permiten ajustar el tamaño de fuente, los
colores de sintaxis, el margen de números de línea y la indentación
predeterminada sin cambiar los bytes del proyecto.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Ajustes nativos de Code con controles de tamaño de fuente, margen, sintaxis e indentación" />
  <br /><sub>Preferencias del editor Code nativo, capturadas con fuente sintética.</sub>
</p>

El espacio de trabajo Code nativo incluye pestañas, fuente con colores de
sintaxis y un editor de copia de trabajo con números de línea, Find,
indentación y undo/redo nativo. Guardar la copia de trabajo abre un diff
exacto; no cambia el proyecto en silencio. Una Guided task puede solicitar
una prueba con nombre revisada explícitamente o una observación aislada de
Python elegible antes de presentar una reparación.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Espacio de trabajo nativo de Chipmunk Code mostrando una Guided task, pestañas de archivos, fuente con colores de sintaxis y controles de revisión explícitos" />
  <br /><sub>Espacio de trabajo Code nativo real capturado con fuente sintética desechable.</sub>
</p>

Code también incluye la creación exclusiva de un archivo fuente/texto revisado
dentro de una carpeta de proyecto existente, la navegación de diagnósticos
reconocida y la recuperación/deshacer de varios archivos respaldada por
registro mientras las versiones guardadas de los archivos sigan coincidiendo.

El registro de ediciones admite la recuperación de versiones exactas y el
deshacer de ediciones guardadas. La recuperación de una Guided task guarda la
configuración inspeccionada de objetivo/ruta/runner, recibos acotados y
huellas de archivo; restaurar una configuración aún requiere una revisión de
fuente nueva y una línea base. Ninguna aprobación anterior se reutiliza.
**Plan** solicita solo candidatos revisados con vista previa de fuente
explícita. **Git history** ofrece comparaciones de solo lectura de
commits/ramas locales y resúmenes de copia acotados sin fuente; **Working
changes** admite aparte un unstage solo del índice revisado y un deshacer
guardado exacto sin cambiar los archivos del disco. **Project Search** da
navegación exacta de texto/símbolos por versión.

Nada se aplica ni se reintenta solo porque un modelo lo sugiera. El runner de
comprobaciones usa presets de comando admitidos, no comandos de shell
arbitrarios generados por el modelo. Los scripts del proyecto se ejecutan con
los permisos de tu cuenta; ejecuta comprobaciones solo en proyectos de
confianza. Revisa tú mismo los cambios y los resultados de las pruebas.

Las comprobaciones de Gradle y Maven requieren un JDK local compatible y un
runner ejecutable o un wrapper de proyecto admitido. Las comprobaciones de
Rust y Go usan ajustes de dependencias sin conexión; pytest requiere un
runner instalado y una configuración de raíz explícita. Los presets de .NET
VSTest y build-only requieren un manifiesto de raíz sin ambigüedad y
dependencias restauradas previamente. Las marcas sin conexión no son un
sandbox de red; el código compilado y el bootstrap del wrapper conservan los
permisos de la cuenta del Mac.

[Guía de programación con tareas reales](../../../docs/Coding-real-task-guide.md) ·
[Hoja de ruta actual y plan de referencia](../../../docs/ROADMAP-delivery-audit.md) · [Fixtures de comparación de programación reproducibles](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

La implementación actual añade **Subagents** en Code para una revisión guiada
de instantáneas de fuente seleccionadas explícitamente (hasta seis archivos,
48 KB). Elige 2–6 roles de revisor diferentes, inspecciona las fuentes y el
conteo de llamadas propuesto y luego aprueba la revisión acotada. Cada rol
recibe contexto independiente. Apple Intelligence se ejecuta en serie; elige
explícitamente una tanda de dos o tres colaboradores en una ruta HTTP local
compatible. El servidor puede encolar solicitudes. La síntesis opcional se
ejecuta solo después de que todos los colaboradores requeridos tengan éxito.
Detén la revisión o guarda su resultado atribuido en Artifacts. Hasta 24
informes acotados se guardan localmente como checkpoints con estados
completado e interrumpido, inspección/renombrado/borrado y exportación
explícita a Artifact, nunca reejecución automática. Los Subagents no ejecutan
pruebas, editan archivos, invocan herramientas, envían mensajes ni realizan
escrituras externas. Las pruebas de fixtures locales y una tarea real de
revisor/síntesis en el dispositivo de Apple verificaron las llamadas
independientes y el traspaso de artifacts. Los hallazgos del modelo aún
necesitan verificación humana. Las revisiones paralelas ofrecen streams
separados y checkpoints parciales duraderos, no un reintento automático ni
garantía de velocidad. Esto no es programación autónoma ni prueba de
equivalencia con OpenCode/Grok.

## Modelos

| Origen del modelo | Configuración | Dónde se ejecuta la inferencia |
| --- | --- | --- |
| Apple Intelligence | Selecciona Apple Intelligence en el selector de modelos cuando esté disponible. | El modelo del sistema de Apple en el dispositivo, en el Mac |
| Modelos locales compatibles | Conecta un servidor compatible con OpenAI en loopback (por ejemplo, oMLX, Ollama o LM Studio) y elige un modelo. | Tu servidor local seleccionado |
| API de OpenAI / Anthropic / Gemini / Grok | Aporta tu propia clave de API y revisa cada solicitud de nube propuesta. Opcionalmente recuerda la clave en este Mac en Keychain; reconecta explícitamente. | El proveedor externo seleccionado; pueden aplicarse cargos |

Chipmunk tiene flujos verificados con oMLX/Qwen local y en el dispositivo de
Apple. La compatibilidad de servidor, modelo y herramientas depende del
runtime seleccionado; la tabla no implica que cada modelo o configuración
haya sido cualificado. Las solicitudes de nube son opcionales y no hay cambio
automático de la inferencia local a una ruta de pago. Las rutas de texto
opcionales de Gemini y Grok y el flujo de clave recordada por proveedor están
verificados mediante transportes sintéticos locales, no cuentas de pago en
vivo. Las suscripciones de chat no otorgan acceso a la API automáticamente.

**Uso de Apple en el dispositivo:** Apple documenta [cargo de inferencia por
solicitud nulo](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
para el modelo local, sin una cuota fija publicada de mensajes en primer
plano. [Las condiciones del sistema pueden limitar la velocidad del
trabajo](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Chipmunk no requiere una clave de API aparte para su ruta de Apple integrada.
Requiere macOS 26 o posterior, un Mac elegible, Apple Intelligence activado y
sus recursos de idioma listos. El tamaño de contexto, el soporte de idioma,
la disponibilidad del modelo, los recursos del sistema y la concurrencia aún
imponen límites. Esto no es contexto ilimitado ni generación ininterrumpida
garantizada, y Chipmunk no usa la ruta de Private Cloud Compute de Apple para
esta función.

[Configuración de modelos, credenciales y detalles de
facturación](../../../docs/User-guide.md#model-choices)

Abre **More → Stats** (o `/stats`) para ver los conteos registrados por
Chipmunk, el uso real de tokens cuando un proveedor lo reporta y un tope de
solicitudes móvil que puedes elegir. Las cuotas de proveedor desconocidas o
los tiempos de renovación de cuota siguen siendo desconocidos; cambiar el
tope de la app no cambia una suscripción externa, una factura ni un límite
del proveedor.

## Plugins

Las extensiones usan concesiones de proyecto explícitas y conexiones de
servicio. Las escrituras revisadas tienen permiso separado de las búsquedas y
son decisiones de un solo uso.

| Integración | Flujos de trabajo disponibles |
| --- | --- |
| GitHub | Busca issues/PRs y revisa diffs; creación de issues revisada y comentarios en issues/PRs mediante una conexión de GitHub CLI autorizada. |
| Gmail | Busca hilos; revisa y crea borradores, o confirma explícitamente un correo a un solo destinatario con un token manual autorizado. |
| Slack | Busca mensajes permitidos; revisa y publica un mensaje independiente en un canal existente y no compartido al que perteneces. |
| Linear | Busca issues; revisa y crea un issue en un equipo autorizado. |
| Sentry | Busca errores de la organización; revisa y añade un comentario de issue en la organización conectada. |
| Context7 | Consulta documentación y ejemplos de bibliotecas. |
| Brave Search | Obtiene enlaces y fragmentos de resultados web. |

Lee la [tabla de servicios y la guía de
conexión](../../../docs/User-guide.md#plugins) antes de configurar una
cuenta. Cada escritura necesita una concesión explícita a nivel de proyecto,
un token existente aportado por el propietario con permisos del proveedor (o
el inicio de sesión de GitHub CLI autorizado) y una aprobación exacta de un
solo uso. Chipmunk no solicita permisos más amplios automáticamente. Las
conexiones de solo búsqueda permanecen de solo lectura; Brave y Context7 no
tienen acciones de escritura. Los envíos masivos, las publicaciones en
DMs/canales compartidos de Slack, las mutaciones de API arbitrarias, el envío
de revisiones de PR y otras escrituras sin documentar no se admiten. La
cualificación de cuentas de proveedor en vivo sigue aparte.

Un adaptador nativo aparte **Plugins → On this Mac · Calendar & Reminders**
admite autorización explícita del sistema operativo, revisión acotada de la
agenda local y creación de eventos/recordatorios aprobados individualmente.
No edita/borra elementos existentes ni crea invitaciones. Las cuentas de
calendario seleccionadas pueden sincronizarse externamente; el permiso del
sistema operativo y el comportamiento de la cuenta en vivo aún necesitan
cualificación. Consulta la [guía de agenda
nativa](../../../docs/User-guide.md#native-calendar-and-reminders).

Para tus propias extensiones, abre **Plugins → Manage custom plugins…** para
registrar un servidor MCP HTTP loopback local, descubrir sus herramientas
anunciadas, inspeccionar el descriptor completo y los argumentos JSON
exactos, y aprobar explícitamente una llamada. La ruta del protocolo local
está verificada con un servidor echo desechable además de pruebas de
fixtures. No es un conector remoto genérico ni un runner automático de
herramientas; los servidores personalizados deben iniciarlos su propietario,
y sus propias acciones pueden acceder a otros archivos o redes. Sin cabeceras
arbitrarias ni llamadas automáticas a herramientas.

## Datos, privacidad y permisos

- Las rutas locales usan tu anfitrión seleccionado y tu biblioteca local. Las
  solicitudes de nube y las búsquedas de plugins divulgan explícitamente sus
  destinos.
- Vincular una carpeta de proyecto no concede acceso ilimitado al modelo.
  Revisa el contenido de los archivos o los extractos seleccionados antes de
  enviarlos.
- Device Link se vincula localmente; cualquier acceso remoto requiere tu
  propia conexión privada, una huella coincidente y una concesión explícita
  del dispositivo.
- El trabajo programado se ejecuta solo mientras Chipmunk está abierto y su
  Mac está disponible.
- La salida del modelo y los resultados de herramientas no se tratan como
  autorización ni como prueba de una acción completada.

### Llevar un artifact entre bibliotecas (cualificación pendiente)

Usa el menú de opciones de un artifact para **Export portable artifact…**.
Exporta el título, tipo y texto actuales; opcionalmente incluye versiones
guardadas o evidencia de fuente copiada. La copia `.chipartifact` aparte no
está cifrada, así que revisa los campos seleccionados y el destino. En
Artifacts, selecciona **Transfer → Import portable artifact…**, revisa la
vista previa e importa como un artifact nuevo y sin enlace. Los artifacts
existentes nunca se sobrescriben, y la copia no incluye acceso a proyectos,
pines, identidades locales ni credenciales de proveedor. La exportación de
texto plano sigue disponible para editores ordinarios.

Para una colección de documentos relacionados, elige **Transfer → Export
artifact packet…** y marca explícitamente 2–20 artifacts. Revisa el texto
actual y opcionalmente incluye versiones guardadas, notas de fuente copiadas
y relaciones entre los documentos marcados; las tres opciones adicionales
están desactivadas de forma predeterminada. El `.chippacket` sin cifrar
(límite de 16 MB) no contiene IDs locales originales, etiquetas, pines,
concesiones de proyecto ni credenciales. **Transfer → Import artifact
packet…** previsualiza el manifiesto y crea identidades nuevas de artifact,
revisión y fuente sin archivar en una sola transacción. Solo las relaciones
incluidas se remapean entre estas copias nuevas. Estos flujos de trabajo
esperan la cualificación final del candidato combinado.

### Hacer copia de seguridad y restaurar una biblioteca

Usa **Settings → Data & backup → Back up** para exportar un archivo
`.chipbackup` sin cifrar. Restáuralo en una biblioteca separada; elige la
biblioteca al iniciar y revisa los schedules restaurados en pausa antes de
activarlos. Mantén las copias de seguridad privadas y nunca las compartas
como adjuntos ordinarios de informes de errores. [Instrucciones de copia de
seguridad, restauración y
recuperación](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Estado del proyecto

Chipmunk se desarrolla de forma independiente y está cualificado actualmente
como candidato local para Mac. La implementación incluye componentes nativos
en Swift y el prototipo original Node/web preservado. La última pasada de
desarrollo incluye fixtures reales de programación local con salida de
pruebas real y un flujo de reparación acotado. No se implica ninguna
reivindicación de superioridad de producto ni de compatibilidad universal.

- [Notas de la versión preview 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Registro de progreso y verificación](../../../V1_PROGRESS.md)
- [Alcance actual y cualificación pendiente](../../../docs/Mac-roadmap-status.md)
- [Auditoría de entrega de la hoja de ruta y plan de referencia
  competitiva](../../../docs/ROADMAP-delivery-audit.md)
- [Guía de versiones y rollback para Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link de un
  solo elemento](../../../docs/Mac-Link.md)
- [Notas de pruebas del prototipo Node
  original](../../../docs/User-guide.md#original-nodeweb-prototype)

La interoperabilidad con dispositivos físicos, las comprobaciones de
proveedor/cuenta en vivo, la accesibilidad y la distribución más amplia
siguen siendo pasos de cualificación abiertos. Para hallazgos reproducibles,
usa la [plantilla de informe de
errores](../../../.github/ISSUE_TEMPLATE/bug_report.md). Mantén los logs
saneados y no incluyas nunca credenciales, chats privados ni códigos de
emparejamiento.

## Por qué empecé Chipmunk

Empecé Chipmunk después de ejecutar modelos locales en mi Mac Studio y
conectarme a ellos desde mi MacBook. El flujo de trabajo requería
configuración separada, un túnel y una CLI, y no podía continuar la misma
conversación de forma fiable en mi teléfono. Quería un solo lugar para las
preguntas ordinarias, la asistencia personal y los proyectos, sin tener que
reconstruir esa configuración cada vez. Chipmunk es mi intento de hacer que
esas herramientas se sientan como un solo espacio de trabajo.

## Atribución del desarrollo

Las contribuciones de Claude Code a Chipmunk se realizan con mis modelos de
IA alojados localmente. Claude Code es la herramienta usada para trabajar con
esos modelos.

Donghui Kim define la dirección del producto. Las contribuciones de IA se
reconocen mediante crédito de coautoría solo cuando Donghui lo solicita
explícitamente. El crédito de coautoría no se añade de forma predeterminada.
El desarrollo y la verificación están documentados en el [registro de
progreso](../../../V1_PROGRESS.md).

## Licencia

[MIT](../../../LICENSE)

<sub>Traducido del commit fuente en inglés <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; los documentos en inglés son canónicos.</sub>
