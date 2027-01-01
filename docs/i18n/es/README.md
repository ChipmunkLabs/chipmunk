<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Icono de la app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Tus modelos. Tu espacio de trabajo. Tus decisiones.</strong></p>

<p align="center">Un espacio de trabajo de IA para macOS que da prioridad a la ejecución local, con una app complementaria para iPhone en desarrollo.</p>

<p align="center">
  <a href="#inicio-rápido">Inicio rápido</a> ·
  <a href="#espacio-de-trabajo">Funciones</a> ·
  <a href="#modelos">Modelos</a> ·
  <a href="../../../docs/User-guide.md">Guía del usuario</a> ·
  <a href="#estado-del-proyecto">Estado del proyecto</a> ·
  <a href="CONTRIBUTING.md">Contribuir</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <strong>Español</strong> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Todos los idiomas</a></p>

Chipmunk reúne las conversaciones cotidianas, los asistentes personales, los
documentos y la programación con aprobación previa en una sola app nativa. Usa
un modelo en tu Mac, mantén tu trabajo organizado en local y retoma tu trabajo desde un dispositivo emparejado cuando el equipo anfitrión esté disponible. Tú eliges a qué
archivos, cuentas y operaciones puede acceder el asistente.

> **Estado del desarrollo:** Chipmunk para macOS 1.0.0 (100) está disponible como New Year
> Preview en GitHub para la evaluación en proyectos de confianza, a cargo de su propietario. No es una versión de producción validada para clientes ni notarizada. La app complementaria para iPhone se ha verificado en el simulador y mediante compilaciones sin firmar; la instalación y el emparejamiento con un
> dispositivo real aún requieren validación.

## Inicio rápido

### macOS

¿Ya tienes una app para Mac compilada? Ábrela. Un perfil nuevo que reúna los requisitos
selecciona automáticamente el modelo gratuito de Apple en el dispositivo
cuando está disponible, sin servidor, clave de API, cuenta ni recurso automático a la nube. Si no está disponible, Chipmunk explica el motivo y ofrece la opción de configurar explícitamente un servidor local; puedes seguir consultando tus chats, artefactos y archivos del proyecto sin un modelo.

Para compilar desde el código fuente, el paquete local probado requiere tener seleccionada la instalación completa de Xcode y un Mac con chip de Apple. La versión mínima de macOS admitida por la app es la 13.0 como objetivo de despliegue; algunas funciones tienen requisitos adicionales de sistema, hardware o conexión.

Desde la raíz del repositorio:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Para compilar y verificar la compilación candidata local optimizada (incluido el proceso opcional de Python con restricciones independientes):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

El diagnóstico de inicio local abre un perfil desechable con un flujo sintético a través de la interfaz de bucle local (loopback), con historial guardado y tokens contabilizados. No
consulta un modelo ni una cuenta real de proveedor. Usa
`bash Tools/qualify-local.sh --help` para activar las pruebas opcionales de diseño de la interfaz nativa y de la cadena de herramientas local.

El entorno de ejecución de Python de versión fijada se obtiene en el paso de compilación explícito,
no durante el uso de la aplicación. Una compilación candidata empaquetada no requiere
instalar Python para las comprobaciones aisladas. La app habitual también puede compilarse sin esa caché opcional.

Empieza con una biblioteca desechable (cierra primero cualquier proceso de
Chipmunk existente):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

El modo temporal separa los datos de la app; **no** es un sandbox del
sistema operativo. La [comprobación aislada de Python](../../../docs/Isolated-Python.md)
opcional es un proceso independiente restringido mediante App Sandbox, disponible solo en
una compilación que integra el entorno de ejecución verificado. Ejecuta una prueba unitaria síncrona (unittest), revisada expresamente en una copia desechable. Nunca escribe en el proyecto
original ni recurre como alternativa a una comprobación ordinaria de confianza. Las demás ejecuciones del proyecto conservan los permisos normales del Mac.

Para la instalación, la reversión y los sistemas compatibles, lee la
[guía de versiones para Mac](../../../docs/Mac-release.md). La vista previa
pública se ofrece como ZIP con su suma de comprobación correspondiente, no
como un instalador notarizado.

### Instalar una versión de GitHub

Descarga el ZIP de la vista previa actual y su suma SHA-256 correspondiente
desde la [página oficial de GitHub Releases](https://github.com/ChipmunkLabs/chipmunk/releases).
El paquete probado para Mac es Apple silicon (arm64); macOS 13.0 es su
objetivo de despliegue, no una garantía de que todas las funciones estén disponibles en ese
sistema. Apple Intelligence requiere un Mac compatible con macOS 26 o
posterior. Opta preferentemente por una versión **firmada con Developer ID y notariada
por Apple**.

En un Mac, verifica el archivo contra la suma de comprobación de la misma
versión (por ejemplo, en Terminal dentro de Descargas, ejecuta
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, sustituyendo el ejemplo por el
nombre del archivo de suma descargado). No instales si los valores difieren.
Haz doble clic en el ZIP verificado para extraerlo y luego mueve el paquete completo `Chipmunk.app` a Applications. Si reemplazas una compilación
anterior, cierra Chipmunk, haz una copia de seguridad de tu biblioteca y
conserva una copia de la app anterior antes de abrir la nueva.

Una vista previa local o de la comunidad claramente etiquetada puede tener
firma ad-hoc en lugar de notarización de Apple. macOS puede advertir que no
puede verificar al desarrollador. Una suma de comprobación correspondiente
verifica la descarga contra la suma publicada; por sí sola no establece la
confianza en su editor.

Solo si confías en el origen y has verificado la descarga, intenta abrir la
app y luego sigue las [instrucciones de aprobación por app de
Apple](https://support.apple.com/en-us/102445) en **System Settings → Privacy
& Security → Open Anyway** si esa opción está disponible. Esto es opcional,
no es necesario para compilaciones notariadas, y no implica que Apple haya certificado la confianza de la app. No desactives Gatekeeper ni anules una advertencia de
malware. Si tienes dudas, compila desde el código fuente o espera una versión
notarizada.

Settings → Help & shortcuts incluye un botón opcional **Check for updates**.
Solo busca la última versión estable pública en GitHub cuando haces clic;
nunca descarga ni ejecuta una actualización y no usa tus credenciales de
GitHub. Las versiones de vista previa o versión preliminar no forman parte de esta
comprobación de versión estable; revisa la página de Releases manualmente para consultar las vistas previas. Las versiones públicas siguen separadas de las compilaciones candidatas sometidas a revisión local. Los mantenedores pueden usar la [guía de firma
de versiones](../../../docs/Release-signing.md) para la compilación
notarizada por Apple aparte y el flujo de trabajo opcional protegido de
GitHub.

### App acompañante para iPhone

Abre [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) en Xcode.
Para pruebas en el simulador y una compilación genérica de iOS sin firmar,
sigue la [guía de la app complementaria para iPhone](../../../Phone/README.md).
La instalación real en iPhone, la firma y el emparejamiento con dispositivos
privados siguen siendo pasos aparte aprobados por el propietario.

## Espacio de trabajo

Consulta la [revisión de funciones y versiones del escritorio
nativo](../../../docs/Desktop-product-research.md) para referencias de diseño
y vistas previas de interfaz sintéticas, y el [sprint de producto
integrado](../../../docs/Sustained-product-sprint.md) para capturas nativas
más recientes y el alcance de verificación.

| Funcionalidad | Lo que puedes hacer |
| --- | --- |
| Chat | Transmite respuestas, elige el contexto local exacto, ramifica desde un turno guardado, marca mensajes, cambia de chat con el teclado, abre ventanas de referencia de solo lectura, recupera borradores y agrupa Projects dentro de Sections. |
| Chip | Un asistente personal con modos de chat, coaching, cuestionario y lluvia de ideas. Los hilos guardados permanecen separados por proveedor. |
| MiniChips | Trabaja con compañeros con nombre en salas compartidas o mensajes directos. Revisa de forma independiente en secuencia o usa explícitamente lotes paralelos acotados en una API local compatible, luego sintetiza y guarda informes de tareas con la autoría indicada. |
| Code | Busca archivos/símbolos indexados, inspecciona commits locales de Git y diffs exactos, elabora un plan explícito y revisado de varios archivos fuente, recupera la configuración de una Guided coding task, previsualiza ediciones y aprueba ejecuciones de comprobación identificada por nombre con evidencia del código de salida real y de las pruebas ejecutadas. |
| Code Review | Inspecciona diffs locales y de pull requests de GitHub, compara revisiones, toma notas a nivel de línea y solicita una revisión con el modelo local. |
| Artifacts | Edición nativa dividida fuente/vista previa, Find y esquema local, ediciones de texto seleccionado tras revisarlas, filtros de proyecto/etiqueta y enlaces de artefactos relacionados, notas respaldadas por fuentes y revisión de citas, progreso de checklist, edición acotada de tablas Markdown/CSV, historial de versiones y texto, PDF con formato de impresión, exportaciones portátiles de un solo artefacto o paquetes verificados de varios artefactos. |
| Schedule | Crea rutinas personales revisadas con fuentes locales, zonas horarias y horas de silencio, inspecciona la bandeja de entrada, pausa opcionalmente las ejecuciones automáticas o activa notificaciones genéricas de resultados de macOS. |
| Activity | Abre desde una sola página local los destinos de revisiones pendientes, tareas, resultados y recibos locales recientes, o revisa un resumen seleccionado para copiarlo o para crear un borrador de Artifact o de Chip. |
| Device Link | Emparea explícitamente un Mac o iPhone, explora la actividad en vivo y los diffs exactos ofrecidos, compara borradores, comparte explícitamente texto completado y guardado, y usa lecturas en caché limitadas y conservadas solo en memoria. Coding Monitor y los permisos de acceso completo de solo lectura y de control son aparte. |
| Menu bar, Scratchpad y Desktop Chip | Abre atajos del espacio de trabajo, consulta el estado del modelo, el uso local y la actividad pendiente con datos sensibles ocultos, edita texto seleccionado del Scratchpad, opcionalmente dicta en el dispositivo y usa un compañero flotante. |
| Stats | Solicitudes reales, tokens de entrada/salida comunicados por el proveedor cuando están disponibles, uso por ruta, totales de las últimas 24 horas y de los últimos 7 días y un límite opcional de solicitudes en la app con la hora en que se habilitará la próxima solicitud. |
| Almacenamiento y copias de seguridad | Mide el almacenamiento categorizado, previsualiza la limpieza de resultados de lectura antiguos elegibles o versiones intermedias de Artifacts, y haz una copia de seguridad o restaura una biblioteca local. Sin borrado automático. |

**Atajos cotidianos:** `⌘N` inicia un chat, `⌘F` busca texto en la
conversación actual, `⌘G` y `⇧⌘G` se mueven entre coincidencias, `⌘K` abre
comandos, `⌥⌘J` cambia de chat y `⌥⌘F` busca en el espacio de trabajo local
guardado entre chats, artefactos, conversaciones de Chip del proveedor
actual, salas de MiniChips y tareas programadas. Usa el botón de archivo o `@file` para
previsualizar texto, texto de PDF extraído localmente u OCR de imagen en el
dispositivo antes de insertar una referencia. Solo se inserta el texto
revisado; el documento/imagen original nunca se sube implícitamente. Las
rutas de acceso a la nube basadas en clave compatibles ofrecen aparte previsualización
exacta de imagen y revisión de envío aprobado para una sola vez. Los binarios se
normalizan y no se conservan en el historial del chat. Usa `@` para
seleccionar referencias o compañeros seleccionados tras la revisión y `/` para acciones o
plantillas de prompt. Abre **Saved prompts** (icono de marcador) en chat o
MiniChips para crear tus propios flujos de trabajo reutilizables con campos que se pueden completar,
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
**Local models** incluye un buscador del catálogo de servidores de bucle local (loopback) que se activa explícitamente; **Cloud models** gestiona rutas de API opcionales; **Usage &
limits** muestra el uso registrado y el límite opcional de solicitudes locales. **Privacy & access** enlaza directamente con los permisos de plugins, los dispositivos emparejados y las tareas programadas, mientras que
**Data & backup** gestiona las ubicaciones de la biblioteca y la
recuperación. El panel de la Menu bar ofrece acciones rápidas del espacio de
trabajo, un resumen seguro del estado del modelo, el uso reciente, ajustes
directos del modelo cuando se necesita configuración o reconexión, y
controles para mostrar/ocultar Desktop Chip. Elige un color de acento
personalizado en **Settings → Appearance**, o importa/exporta un archivo
`.chiptheme` acotado y de solo datos con vista previa de contraste
claro/oscuro. En **Menu bar & Chip**, selecciona la mascota clásica Pixel, el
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
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats mostrando conteos de solicitudes de ejemplo, tokens y un límite de uso opcional en una ventana temporal deslizante" />
  <br /><sub>Stats en modo oscuro, con uso de ejemplo sintético.</sub>
</p>

Stats incluye un gráfico de actividad de ventana temporal deslizante accesible para intentos
registrados y resultados completados, en lugar de una cuota de cuenta de
proveedor inferida.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Gráfico nativo de actividad de uso en una ventana temporal deslizante mostrando intentos completados y otros registrados" />
  <br /><sub>Actividad de uso nativa real con intentos registrados sintéticos.</sub>
</p>

**Data &amp; backup → Optimize library storage** muestra una vista previa de los resultados antiguos de tareas programadas que se pueden limpiar y las revisiones intermedias de artefactos. Cada
categoría tiene una confirmación separada; los chats actuales, artefactos,
archivos de proyecto, credenciales y copias de seguridad en otras ubicaciones
no se borran con esta función.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Revisión nativa de optimización de almacenamiento de la biblioteca con resultados exactos de schedule antiguos elegibles y opciones de revisión de artifacts" />
  <br /><sub>Revisión de almacenamiento local real con datos de prueba sintéticos desechables.</sub>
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
explícitamente en una próxima respuesta del Mac; sin recopilación automática de recuerdos, sin compartir entre proveedores ni permiso para dispositivos remotos.

### Team review de MiniChips

Usa **Team review** en la sala de MiniChips para elegir varios colaboradores
independientes y, opcionalmente, un colaborador distinto encargado de la síntesis final. Cada uno
recibe el mismo resumen sin ver los informes anteriores; el colaborador encargado de la síntesis reúne después las contribuciones completadas e identifica desacuerdos o
verificación pendiente. Revisa el plan de destinatarios antes de enviar, detén
o reanuda el trabajo sin terminar y guarda un informe de tarea con atribución
en Artifacts. Las rutas HTTP locales pueden ejecutar explícitamente dos o
tres solicitudes independientes a la vez; el servidor compatible puede
encolarlas. Apple Intelligence usa ejecución serial. Un lote parcial nunca se vuelve a ejecutar de forma automática, ni se sintetizan automáticamente informes incompletos. Un reintento
verifica la ruta y el perfil paralelos originales.

Los traspasos secuenciales ordinarios y las conversaciones privadas con
compañeros siguen disponibles. Para revisiones de equipo estructuradas, el
reintento conserva los perfiles y modelos de turno originales. Si el rol, las
instrucciones o el modelo finalmente elegido de un compañero cuyo trabajo sigue pendiente ha cambiado,
restablece esas opciones o inicia una nueva revisión. El traspaso secuencial
ordinario puede usar los perfiles/modelos actuales para el trabajo sin
terminar, así que inspecciona la autoría que consta en el informe antes de comparar
ejecuciones. [Guía del flujo de trabajo de MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Sala de equipo MiniChips con tres compañeros seleccionados, un plan de revisión independiente y una tarea de borrador" />
  <br /><sub>Plan de revisión de MiniChips con texto de tarea sintético y etiquetas del modelo local.</sub>
</p>

### Programar con evidencia

Prueba **Code** (⌘6) desde un chat nuevo. **Create practice project…** ofrece
dos pequeños desafíos de Python. Elige **Count pages**, revisa cada archivo
en una carpeta temporal y luego elige **Review guided repair**. Once
registros en páginas de cinco deberían necesitar tres páginas. Inspecciona la ejecución inicial para ver dónde el código original deja uno fuera.

Para tu propia carpeta de confianza, abre **More → Code → Guided coding
task**.

1. Elige el proyecto, los archivos existentes relevantes y una comprobación compatible, identificada por su nombre.
2. Revisa el comando exacto y aprueba una ejecución inicial de referencia.
3. Prepara cambios o permite que el modelo local proponga reemplazos usando
   solo tus instantáneas del código fuente revisadas y un extracto de los resultados reales de las pruebas.
4. Revisa cada diff. Para propuestas de Python elegibles, **Test a copy…** te
   permite ejecutar una prueba unitaria (unittest) protegida en el proceso de trabajo restringido incluido
   antes de escribir. Puedes volver al editor o aplicar la edición
   explícitamente.
5. Aprueba aparte la ejecución de comprobación final. Inspecciona el código real de salida y si el ejecutor indicó que se habían ejecutado pruebas. Una comprobación por nombre no se considera validada si no se ejecutó ninguna prueba coincidente o si el recuento de pruebas en la salida no pudo confirmarse. Si falla, hay hasta tres rondas de reparación
   controladas por el propietario cuando los resultados de las pruebas lo justifiquen.

**Save checkpoint… → Minimal JSON** registra recuentos de archivos y resultados
observados sin comandos, rutas, registros, objetivos ni texto del proyecto.
**Preview receipt…** muestra el mismo resumen que puede leer sin conexión la
app complementaria para iPhone. La exportación describe una ejecución pasada y
no confiere permiso alguno para ejecutar, editar o emparejar dispositivos.

Los ajustes específicos de Code permiten ajustar el tamaño de fuente, los
colores del resaltado de sintaxis, el margen de números de línea y la indentación
predeterminada sin cambiar los bytes del proyecto.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Ajustes nativos de Code con controles de tamaño de fuente, margen, sintaxis e indentación" />
  <br /><sub>Preferencias del editor Code nativo, capturadas con código fuente sintético.</sub>
</p>

El espacio de trabajo Code nativo incluye pestañas, fuente con colores del resaltado de sintaxis y un editor de copia de trabajo con números de línea, Find,
indentación y las funciones nativas de deshacer y rehacer. Guardar la copia de trabajo abre un diff
exacto; no modifica el proyecto sin autorización. Una Guided task puede solicitar
una prueba con nombre revisada explícitamente o una observación de Python aislada que reúna los requisitos antes de presentar una reparación.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Espacio de trabajo nativo de Chipmunk Code mostrando una Guided task, pestañas de archivos, fuente con colores de sintaxis y controles de revisión explícitos" />
  <br /><sub>Espacio de trabajo Code nativo real capturado con código fuente sintético desechable.</sub>
</p>

Code también incluye la creación exclusiva de un archivo fuente/texto revisado
dentro de una carpeta de proyecto existente, la navegación por diagnósticos reconocidos y la recuperación y reversión de cambios en varios archivos a partir de un registro mientras las versiones guardadas de los archivos sigan coincidiendo.

El registro de ediciones admite la recuperación de versiones exactas y la reversión de ediciones guardadas. La recuperación de una Guided task guarda la
configuración revisada del objetivo, la ruta y el ejecutor, comprobantes de alcance limitado y huellas de archivos; restaurar una configuración aún requiere una nueva revisión del código fuente y una ejecución inicial de referencia. Ninguna aprobación anterior se reutiliza.
**Plan** solicita solo candidatos revisados con vista previa de fuente
explícita. **Git history** ofrece comparaciones de solo lectura de
commits/ramas locales y resúmenes acotados para copiar, sin código fuente; **Working
changes** admite aparte una retirada revisada del área de preparación (unstage) que afecta únicamente al índice y una reversión exacta de los cambios guardados sin cambiar los archivos del disco. **Project Search** da
navegación por texto y símbolos vinculada a una versión exacta.

Nada se aplica ni se reintenta solo porque un modelo lo sugiera. El ejecutor de comprobaciones usa comandos preconfigurados admitidos, no comandos de shell
arbitrarios generados por el modelo. Los scripts del proyecto se ejecutan con
los permisos de tu cuenta; ejecuta comprobaciones solo en proyectos de
confianza. Revisa tú mismo los cambios y los resultados de las pruebas.

Las comprobaciones de Gradle y Maven requieren un JDK local compatible y un
ejecutor disponible o un script envolvente de proyecto admitido. Las comprobaciones de
Rust y Go usan ajustes de dependencias sin conexión; pytest requiere un
ejecutor instalado y una configuración de raíz explícita. Los comandos preconfigurados de .NET
VSTest y build-only requieren un manifiesto de raíz sin ambigüedad y
dependencias restauradas previamente. Las opciones sin conexión no son un
sandbox de red; el código de compilación y la inicialización del script envolvente conservan los
permisos de la cuenta del Mac.

[Guía de programación con tareas reales](../../../docs/Coding-real-task-guide.md) ·
[Hoja de ruta actual y plan de referencia](../../../docs/ROADMAP-delivery-audit.md) · [Fixtures de comparación de programación reproducibles](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

La implementación actual añade **Subagents** en Code para una revisión guiada
de instantáneas del código fuente seleccionadas explícitamente (hasta seis archivos,
48 KB). Elige 2–6 roles de revisor diferentes, inspecciona las fuentes y el número de llamadas propuesto y luego aprueba la revisión acotada. Cada rol
recibe contexto independiente. Apple Intelligence se ejecuta en serie; elige
explícitamente una tanda de dos o tres colaboradores en una ruta HTTP local
compatible. El servidor puede encolar solicitudes. La síntesis opcional se
ejecuta solo después de que todos los colaboradores requeridos tengan éxito.
Detén la revisión o guarda su resultado atribuido en Artifacts. Se guardan localmente hasta 24 informes de alcance limitado como puntos de control, con estado completado o interrumpido. Se pueden consultar, renombrar, eliminar y exportar explícitamente a Artifact, pero nunca volver a ejecutar de forma automática. Los Subagents no ejecutan
pruebas, editan archivos, invocan herramientas, envían mensajes ni realizan
escrituras externas. Las pruebas con datos locales preparados y una tarea real de revisión y síntesis en el dispositivo Apple verificaron las llamadas
independientes y el traspaso de artefactos. Los hallazgos del modelo aún
necesitan verificación humana. Las revisiones paralelas ofrecen flujos separados y puntos de control parciales duraderos, sin reintentos automáticos ni garantías de velocidad. Esto no es programación autónoma ni prueba de
equivalencia con OpenCode/Grok.

## Modelos

| Origen del modelo | Configuración | Dónde se ejecuta la inferencia |
| --- | --- | --- |
| Apple Intelligence | Selecciona Apple Intelligence en el selector de modelos cuando esté disponible. | El modelo del sistema de Apple en el dispositivo, en el Mac |
| Modelos locales compatibles | Conecta un servidor compatible con OpenAI en loopback (por ejemplo, oMLX, Ollama o LM Studio) y elige un modelo. | Tu servidor local seleccionado |
| API de OpenAI / Anthropic / Gemini / Grok | Aporta tu propia clave de API y revisa cada solicitud de nube propuesta. Opcionalmente recuerda la clave en este Mac en Keychain; reconecta explícitamente. | El proveedor externo seleccionado; pueden aplicarse cargos |

Chipmunk tiene flujos verificados con oMLX/Qwen local y en el dispositivo Apple. La compatibilidad de servidor, modelo y herramientas depende del
entorno de ejecución seleccionado; la tabla no implica que cada modelo o configuración
haya pasado la validación. Las solicitudes de nube son opcionales y la inferencia local nunca cambia automáticamente a una modalidad de pago. Las rutas de texto
opcionales de Gemini y Grok y el flujo de conservación de claves por proveedor están
verificados mediante transportes sintéticos locales, no cuentas de pago en
vivo. Las suscripciones de chat no otorgan acceso a la API automáticamente.

**Uso de Apple en el dispositivo:** Apple documenta [que no hay ningún cargo por inferencia por solicitud](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
para el modelo local, sin que haya publicado una cuota fija de mensajes en primer plano. [Las condiciones del sistema pueden limitar la velocidad del
trabajo](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Chipmunk no requiere una clave de API aparte para su ruta de Apple integrada.
Requiere macOS 26 o posterior, un Mac compatible, Apple Intelligence activado y
sus recursos de idioma listos. El tamaño de contexto, el soporte de idioma,
la disponibilidad del modelo, los recursos del sistema y la concurrencia aún
imponen límites. Esto no es contexto ilimitado ni generación ininterrumpida
garantizada, y Chipmunk no usa la ruta de Private Cloud Compute de Apple para
esta función.

[Configuración de modelos, credenciales y detalles de
facturación](../../../docs/User-guide.md#model-choices)

Abre **More → Stats** (o `/stats`) para ver los recuentos registrados por
Chipmunk, el uso real de tokens cuando un proveedor lo indica y un límite de solicitudes en una ventana deslizante que puedes elegir. Las cuotas de proveedor desconocidas o
los momentos de renovación de la cuota siguen siendo desconocidos; cambiar el
tope de la app no cambia una suscripción externa, una factura ni un límite
del proveedor.

## Plugins

Las extensiones usan permisos explícitos por proyecto y conexiones de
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
cuenta. Cada escritura necesita un permiso explícito por proyecto,
un token existente aportado por el propietario con permisos del proveedor (o
el inicio de sesión de GitHub CLI autorizado) y una aprobación exacta de un
solo uso. Chipmunk no solicita permisos más amplios automáticamente. Las
conexiones de solo búsqueda permanecen de solo lectura; Brave y Context7 no
tienen acciones de escritura. Los envíos masivos, las publicaciones en
DMs/canales compartidos de Slack, las mutaciones de API arbitrarias, el envío
de revisiones de PR y otras escrituras sin documentar no se admiten. La
validación de cuentas reales de proveedores sigue aparte.

Un adaptador nativo aparte **Plugins → On this Mac · Calendar & Reminders**
admite autorización explícita del sistema operativo, revisión acotada de la
agenda local y creación de eventos/recordatorios aprobados individualmente.
No modifica ni borra elementos existentes ni crea invitaciones. Las cuentas de
calendario seleccionadas pueden sincronizarse externamente; el permiso del
sistema operativo y el comportamiento con cuentas reales aún necesitan
validación. Consulta la [guía de agenda
nativa](../../../docs/User-guide.md#native-calendar-and-reminders).

Para tus propias extensiones, abre **Plugins → Manage custom plugins…** para
registrar un servidor MCP HTTP loopback local, descubrir sus herramientas
anunciadas, inspeccionar el descriptor completo y los argumentos JSON
exactos, y aprobar explícitamente una llamada. La ruta del protocolo local
está verificada con un servidor de eco desechable además de pruebas de
conjuntos de prueba. No es un conector remoto genérico ni un ejecutor automático de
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
  propia conexión privada, una huella coincidente y un permiso explícito concedido al dispositivo.
- El trabajo programado se ejecuta solo mientras Chipmunk está abierto y su
  Mac está disponible.
- La salida del modelo y los resultados de herramientas no se tratan como
  autorización ni como prueba de una acción completada.

### Llevar un artifact entre bibliotecas (cualificación pendiente)

Usa el menú de opciones de un artefacto para **Export portable artifact…**.
Exporta el título, tipo y texto actuales; opcionalmente incluye versiones
guardadas o evidencia de fuente copiada. La copia `.chipartifact` aparte no
está cifrada, así que revisa los campos seleccionados y el destino. En
Artifacts, selecciona **Transfer → Import portable artifact…**, revisa la
vista previa e importa como un artefacto nuevo y sin enlace. Los artefactos existentes nunca se sobrescriben, y la copia no incluye acceso a proyectos,
elementos fijados, identidades locales ni credenciales de proveedor. La exportación de
texto plano sigue disponible para editores de texto habituales.

Para una colección de documentos relacionados, elige **Transfer → Export
artifact packet…** y marca explícitamente 2–20 artefactos. Revisa el texto actual y, de forma opcional, incluye versiones guardadas, notas de fuente copiadas
y relaciones entre los documentos marcados; las tres opciones adicionales
están desactivadas de forma predeterminada. El `.chippacket` sin cifrar
(límite de 16 MB) no contiene IDs locales originales, etiquetas, elementos fijados,
permisos de proyecto ni credenciales. **Transfer → Import artifact
packet…** previsualiza el manifiesto y crea identidades nuevas de artefacto,
revisión y fuente sin clasificar en una sola transacción. Solo las relaciones
incluidas se reasignan entre estas copias nuevas. Estos flujos de trabajo
están pendientes de la validación final del candidato combinado.

### Hacer copia de seguridad y restaurar una biblioteca

Usa **Settings → Data & backup → Back up** para exportar un archivo
`.chipbackup` sin cifrar. Restáuralo en una biblioteca separada; elige la
biblioteca al iniciar y revisa las tareas programadas restauradas y en pausa antes de
activarlos. Mantén las copias de seguridad privadas y nunca las compartas
como adjuntos ordinarios de informes de errores. [Instrucciones de copia de
seguridad, restauración y
recuperación](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Estado del proyecto

Chipmunk se desarrolla de forma independiente y está validado actualmente
como candidato local para Mac. La implementación incluye componentes nativos
en Swift y el prototipo original Node/web preservado. La última etapa de desarrollo incluye conjuntos de prueba reales de programación local con salida de
pruebas real y un flujo de reparación acotado. Esto no supone una afirmación de superioridad frente a otros productos ni de compatibilidad universal.

- [Notas de la versión preview 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Registro de progreso y verificación](../../../V1_PROGRESS.md)
- [Alcance actual y validación pendiente](../../../docs/Mac-roadmap-status.md)
- [Auditoría de entrega de la hoja de ruta y plan de referencia
  competitiva](../../../docs/ROADMAP-delivery-audit.md)
- [Guía de versiones y reversión para Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link de un
  solo elemento](../../../docs/Mac-Link.md)
- [Notas de pruebas del prototipo Node
  original](../../../docs/User-guide.md#original-nodeweb-prototype)

La interoperabilidad con dispositivos físicos, las comprobaciones con proveedores y cuentas reales, la accesibilidad y la distribución más amplia
siguen siendo aspectos pendientes de validación. Para hallazgos reproducibles,
usa la [plantilla de informe de
errores](../../../.github/ISSUE_TEMPLATE/bug_report.md). Mantén los registros libres de datos sensibles y no incluyas nunca credenciales, chats privados ni códigos de
emparejamiento.

## Por qué empecé Chipmunk

Empecé Chipmunk después de ejecutar modelos locales en mi Mac Studio y
conectarme a ellos desde mi MacBook. El flujo de trabajo requería
configuración separada, un túnel y una CLI, y no podía continuar la misma
conversación de forma fiable en mi teléfono. Quería un solo lugar para las preguntas cotidianas, la asistencia personal y los proyectos, sin tener que
reconstruir esa configuración cada vez. Chipmunk es mi intento de integrar esas herramientas en un solo espacio de trabajo.

## Atribución del desarrollo

Las contribuciones de Claude Code a Chipmunk se realizan con mis modelos de
IA alojados localmente. Claude Code es la herramienta usada para trabajar con
esos modelos.

Donghui Kim define el rumbo del producto. Las contribuciones de IA se
reconocen mediante crédito de coautoría solo cuando Donghui lo solicita
explícitamente. El crédito de coautoría no se añade de forma predeterminada.
El desarrollo y la verificación están documentados en el [registro de
progreso](../../../V1_PROGRESS.md).

## Licencia

[MIT](../../../LICENSE)

<sub>Traducido del commit fuente en inglés <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; los documentos en inglés son canónicos.</sub>
