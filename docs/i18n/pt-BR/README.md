<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Ícone do app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Seus modelos. Seu espaço de trabalho. Suas decisões.</strong></p>

<p align="center">Um espaço de trabalho de IA para macOS que prioriza a execução local, com um app complementar para iPhone em desenvolvimento.</p>

<p align="center">
  <a href="#início-rápido">Início rápido</a> ·
  <a href="#espaço-de-trabalho">Recursos</a> ·
  <a href="#opções-de-modelos">Modelos</a> ·
  <a href="../../../docs/User-guide.md">Guia do usuário</a> ·
  <a href="#status-do-projeto">Status do projeto</a> ·
  <a href="CONTRIBUTING.md">Contribuindo</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <strong>Português (Brasil)</strong> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Todos os idiomas</a></p>

Chipmunk reúne conversas do dia a dia, assistentes pessoais, documentos e
programação com aprovação prévia em um único app nativo. Use um modelo no seu
Mac, mantenha seu trabalho organizado localmente e retome seu trabalho em um dispositivo pareado quando o computador anfitrião estiver disponível. Você escolhe a quais arquivos,
contas e operações o assistente pode acessar.

> **Status de desenvolvimento:** a versão 1.0.0 (100) do Chipmunk para macOS está disponível
> como New Year Preview no GitHub para avaliação pelo proprietário em projetos de confiança. Não se trata de uma versão de produção validada para clientes nem notarizada. O app complementar para iPhone foi verificado no simulador e por meio de uma compilação sem assinatura; a instalação e o pareamento com um
> dispositivo real ainda exigem validação.

## Início rápido

### macOS

Já tem o app do Mac compilado? Abra-o. Um perfil novo que atenda aos requisitos
seleciona automaticamente o modelo gratuito da Apple no dispositivo, quando
disponível, sem servidor, chave de API, conta ou alternativa automática na nuvem. Se não
estiver disponível, o Chipmunk explica o motivo e oferece a opção de configurar explicitamente um servidor local; você pode continuar consultando conversas, artefatos e arquivos de projeto sem um modelo.

Para compilar o pacote local testado a partir do código-fonte, é preciso selecionar a instalação completa do Xcode e usar um Mac com chip da Apple. O alvo mínimo de implantação do app é o macOS 13.0; cada recurso pode ter requisitos adicionais de sistema, hardware ou conexão.

A partir da raiz do repositório:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Para compilar e verificar a versão candidata local otimizada (incluindo o processo Python opcional, sujeito a restrições próprias):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

O diagnóstico de inicialização local abre um perfil descartável com um fluxo sintético pela interface local de loopback, incluindo histórico salvo e tokens informados. Ele
não consulta um modelo nem uma conta real de provedor. Use
`bash Tools/qualify-local.sh --help` para ativar os testes opcionais de layout nativo e da cadeia de ferramentas local.

O ambiente de execução do Python, com versão fixada, é baixado na etapa explícita de compilação, e não durante o uso do app. Uma versão candidata empacotada não exige instalar Python para as
verificações isoladas. O app padrão também pode ser compilado sem esse cache
opcional.

Comece com uma biblioteca descartável (encerre antes qualquer processo do
Chipmunk existente):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

O modo temporário separa os dados do app; ele **não** é um sandbox do
sistema. A [verificação Python isolada](../../../docs/Isolated-Python.md)
opcional é um processo separado, restrito pelo App Sandbox, disponível apenas em
uma compilação que inclui o ambiente de execução verificado. Ele executa um teste unitário síncrono (unittest), revisado explicitamente em uma cópia descartável. Nunca escreve no
projeto original nem recorre a uma verificação comum de confiança como alternativa. Outras
execuções de projeto mantêm as permissões normais do Mac.

Para instalação, reversão e sistemas compatíveis, leia o
[guia de versões para Mac](../../../docs/Mac-release.md). A prévia pública é
fornecido como um ZIP com um checksum correspondente, não como um instalador
notarizado.

### Instalando um release do GitHub

Baixe o ZIP do preview atual e o checksum SHA-256 correspondente na
[página oficial de Releases do GitHub](https://github.com/ChipmunkLabs/chipmunk/releases).
O pacote testado para Mac é destinado a chips da Apple (arm64); o macOS 13.0 é seu alvo de implantação, não uma garantia de que todos os recursos funcionam nesse
sistema. O Apple Intelligence exige um Mac compatível com macOS 26 ou
posterior. Prefira um release **assinado com Developer ID e notarizado pela
Apple**.

Em um Mac, verifique o arquivo contra o checksum do mesmo release (por
exemplo, no Terminal, na pasta Downloads, execute
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, substituindo o exemplo pelo nome
do arquivo de checksum baixado). Não instale se os valores diferirem. Dê dois
cliques no ZIP verificado para extraí-lo e depois mova o pacote
`Chipmunk.app` inteiro para Applications. Se estiver substituindo uma versão anterior, encerre o Chipmunk, faça backup da sua biblioteca e guarde uma
cópia do app anterior antes de abrir o novo.

Uma prévia local ou da comunidade, claramente rotulada, pode ter assinatura
ad-hoc em vez de notarização pela Apple. O macOS pode avisar que não consegue
verificar o desenvolvedor. Um checksum correspondente confere o download com o
checksum publicado; isso, por si só, não estabelece confiança no seu
responsável pela publicação.

Somente se você confia na origem e já verificou o download, tente abrir o app
e siga as [instruções de aprovação por app da
Apple](https://support.apple.com/en-us/102445) em **System Settings → Privacy
& Security → Open Anyway**, se essa opção estiver disponível. Isso é
opcional, não é necessário para compilações notarizadas e não significa que a Apple tenha reconhecido o app como confiável. Não desative o Gatekeeper nem ignore um alerta sobre software malicioso. Em caso de dúvida, compile a partir do código-fonte ou espere uma versão notarizada.

Settings → Help & shortcuts inclui um botão opcional **Check for updates**.
Ele verifica a versão estável pública mais recente no GitHub somente quando
você clica nele, nunca baixa nem executa uma atualização e não usa suas
credenciais do GitHub. Versões preliminares ou de demonstração não fazem parte dessa
verificação de versão estável; revise a página de Releases manualmente para
ver as prévias. As versões públicas permanecem separadas das versões candidatas à revisão local. Mantenedores podem usar o [guia de assinatura de
releases](../../../docs/Release-signing.md) para o build notarizado pela
Apple separado e o fluxo de trabalho protegido opcional do GitHub.

### Companheiro para iPhone

Abra [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) no Xcode.
Para testes no simulador e uma compilação genérica de iOS sem assinatura, siga o
[guia do app complementar para iPhone](../../../Phone/README.md). A instalação real
no iPhone, a assinatura e o pareamento com um dispositivo privado continuam
sendo passos separados, aprovados pelo proprietário.

## Espaço de trabalho

Veja a [revisão de recursos e versões do
desktop nativo](../../../docs/Desktop-product-research.md) para referências de
design e prévias sintéticas da interface, e o [sprint integrado de
produto](../../../docs/Sustained-product-sprint.md) para capturas de tela nativas
mais recentes e o escopo de verificação.

| Recurso | O que você pode fazer |
| --- | --- |
| Chat | Receba respostas em streaming, escolha o contexto local exato, crie uma ramificação a partir de um turno salvo, marque mensagens, troque de chat pelo teclado, abra janelas de referência somente leitura, recupere rascunhos e agrupe Projects dentro de Sections. |
| Chip | Um assistente pessoal com modos de chat, coaching, quiz e brainstorm. Threads salvas permanecem separadas por provedor. |
| MiniChips | Trabalhe com colegas de equipe identificados pelo nome em salas compartilhadas ou em mensagens diretas. Revise de forma independente e em sequência, ou use explicitamente lotes paralelos com limite em uma API local compatível, e depois sintetize e salve relatórios de tarefa com atribuição. |
| Code | Pesquise arquivos/símbolos indexados, inspecione commits Git locais e diffs exatos, monte um plano explícito de edição de vários arquivos de código, sujeito a revisão, recupere uma configuração de Guided coding task, visualize edições e aprove a execução de verificações identificadas pelo nome, com o código de saída real e evidências de testes efetivamente executados. |
| Code Review | Inspecione diffs locais e de pull request do GitHub, compare revisões, faça anotações por linha e peça uma revisão com modelo local. |
| Artifacts | Edição nativa com a fonte e a prévia lado a lado, Find e sumário locais, alterações revisadas no texto selecionado, filtros por projeto/tag e links entre artefatos relacionados, memos com base em fonte e revisão de citações, progresso de checklist, edição limitada de tabelas Markdown/CSV, histórico e texto das versões, PDF em formato de impressão, exportação portátil de um único artefato ou pacotes verificados de vários artefatos. |
| Schedule | Crie rotinas pessoais revisadas com fontes locais, fusos horários e horas de silêncio, inspecione a caixa de entrada, pause opcionalmente execuções automáticas ou habilite notificações genéricas de resultado do macOS. |
| Activity | Abra, de uma única página local, os itens correspondentes às revisões pendentes, tarefas, resultados e comprovantes locais recentes, ou revise um resumo selecionado para copiar ou gerar um rascunho em Artifact ou Chip. |
| Device Link | Pareie explicitamente um Mac ou iPhone, acompanhe a atividade ao vivo e confira os diffs exatos disponibilizados, compare rascunhos, compartilhe explicitamente um texto salvo e concluído e use leitura em cache limitada e somente em memória. Coding Monitor, o acesso completo somente para leitura e as permissões de controle são modalidades distintas. |
| Menu bar, Scratchpad e Desktop Chip | Abra atalhos do espaço de trabalho, veja o estado do modelo, o uso local e a atividade pendente com dados sensíveis ocultos, edite texto selecionado do Scratchpad, opcionalmente dite no dispositivo e use um assistente flutuante. |
| Stats | Solicitações reais, tokens de entrada/saída informados pelo provedor quando disponíveis, uso por rota, totais em janelas móveis de 24 horas e 7 dias e um limite opcional de solicitações no app, com o horário em que uma nova solicitação estará disponível. |
| Armazenamento e backups | Meça o armazenamento categorizado, visualize a limpeza de resultados de leitura antigos elegíveis ou versões intermediárias de Artifact e faça backup ou restaure uma biblioteca local. Sem exclusão automática. |

**Atalhos do dia a dia:** `⌘N` inicia um chat, `⌘F` encontra texto na
conversa atual, `⌘G` e `⇧⌘G` movem entre as correspondências, `⌘K` abre
comandos, `⌥⌘J` troca de chat e `⌥⌘F` pesquisa o espaço de trabalho local
salvo em chats, artefatos, conversas do Chip do provedor atual, salas do MiniChips e tarefas agendadas. Use o botão de arquivo ou `@file` para visualizar texto,
texto de PDF extraído localmente ou OCR de imagem no dispositivo antes de
inserir uma referência. Somente o texto revisado é inserido; o
documento/imagem original nunca é enviado implicitamente. Rotas em nuvem
baseadas em chave de API, suportadas, oferecem separadamente visualização exata
da imagem e revisão de envio de uso único. Binários são normalizados e não são
retidos no histórico do chat. Use `@` para selecionar referências ou
colegas de equipe selecionados após revisão e `/` para ações ou modelos de prompt. Abra
**Saved prompts** (ícone de marcador) no chat ou no MiniChips para criar seus próprios fluxos de trabalho reutilizáveis com campos a preencher, visualize o texto preenchido
e insira sem enviar. Em um chat de projeto, o ícone de nota abre um resumo por
projeto; use o botão de revisão de contexto para incluir explicitamente essa
revisão exata em uma resposta local. A revisão em nuvem tem uma opção separada, desmarcada por padrão, para incluir o resumo. Envios comuns e vinculados não o incluem
automaticamente.

Escolha e reordene ferramentas opcionais em **Settings → Sidebar** ou
**More → Customize sidebar**. O menu More normal contém apenas as ferramentas
ocultas e a ação de personalização.

Abra Settings com `⌘,`. **General** salva o atalho de envio de sua preferência,
instruções padrão de resposta opcionais, o tamanho do texto, a largura de
leitura, o comportamento de inicialização e o acompanhamento de respostas ao
vivo. **Local models** inclui um buscador de catálogos restrito a servidores na interface de loopback, acionado explicitamente; **Cloud models** gerencia rotas de API
opcionais; **Usage & limits** mostra o uso real registrado e o limite opcional
de solicitações local. **Privacy & access** dá acesso direto a permissões de plugins, dispositivos pareados e agendamentos, enquanto **Data & backup**
cuida dos locais da biblioteca e da recuperação. O painel da Menu bar oferece
ações rápidas do espaço de trabalho, um resumo seguro do estado do modelo, uso
recente, configurações diretas do modelo quando a configuração ou a
reconexão é necessária e controles de mostrar/ocultar o Desktop Chip. Escolha
uma cor de destaque personalizada em **Settings → Appearance** ou
importe/exporte um arquivo `.chiptheme` limitado, apenas com dados, com prévia do contraste claro/escuro. Em **Menu bar & Chip**, escolha o mascote Pixel
clássico, o Plush Chip de corpo inteiro ou importe até oito imagens pessoais
PNG/JPEG para a sua biblioteca local. As seleções existentes de Pixel são
preservadas. Imagens pessoais usam movimento suave e marcadores de estado.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Plush Chip original, de corpo inteiro, em doze poses de atividade" />
  <br /><sub>Estados de atividade do Plush Chip, gerados pelo mecanismo de renderização nativo.</sub>
</p>

Organize **Sections → Projects → chats** na barra lateral. Crie uma seção e, em seguida, crie ou mova projetos para dentro dela; os projetos sem seção permanecem na área de Sections. Chats avulsos podem pertencer diretamente a uma seção.
Chats fixados ou arquivados têm prioridade de exibição. Remover uma seção nunca exclui seus projetos, conversas, rascunhos, links de pasta ou política de
permissões.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats mostrando contagens de solicitação de exemplo, tokens e um limite de uso opcional em janela móvel" />
  <br /><sub>Stats no modo escuro, com uso de exemplo sintético.</sub>
</p>

O Stats inclui um gráfico de atividade em janelas móveis acessível para tentativas
registradas e resultados concluídos, em vez de uma cota da conta do provedor estimada indiretamente.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Gráfico nativo de atividade de uso em janela móvel, mostrando tentativas concluídas e outras registradas" />
  <br /><sub>Atividade real de uso nativa, com tentativas registradas sintéticas.</sub>
</p>

**Data &amp; backup → Optimize library storage** mostra uma prévia dos resultados antigos de tarefas agendadas que podem ser limpos e das revisões intermediárias de artefatos. Cada
categoria tem uma confirmação separada; chats, artefatos, arquivos de projeto,
credenciais e backups mantidos em outros locais não são excluídos por esse
recurso.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Revisão nativa de otimização do armazenamento da biblioteca, com os resultados antigos de schedule elegíveis exatos e as opções de revisão de artifact" />
  <br /><sub>Revisão real de armazenamento local, com registros sintéticos descartáveis.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Chipmunk Settings pesquisável, com categorias de espaço de trabalho, modelo, privacidade e biblioteca" />
  <br /><sub>Settings: as preferências comuns ficam em um só lugar.</sub>
</p>

Veja o [guia do usuário do espaço de
trabalho](../../../docs/User-guide.md#workspace) para controles, atalhos,
recursos individuais e limitações.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Pesquisa unificada do espaço de trabalho local, com resultados sintéticos de documento e de tarefa" />
  <br /><sub>A pesquisa do espaço de trabalho roda de forma privada e não usa chamada de modelo.</sub>
</p>

**Notas pessoais do Chip:** preferências locais opcionais, escritas pelo
proprietário, por provedor selecionado. Revise e edite as notas e inclua-as
explicitamente em uma próxima resposta do Mac; sem coleta automática de dados da memória, sem compartilhamento entre provedores e sem permissão concedida a dispositivo remoto.

### Team review no MiniChips

Use **Team review** na sala do MiniChips para escolher vários colaboradores
independentes e, opcionalmente, um colaborador separado encarregado da síntese final. Cada um recebe
o mesmo resumo sem ser influenciado por relatórios anteriores; esse colaborador reúne as contribuições concluídas e identifica divergências ou
verificação pendente. Revise o plano de destinatários antes de enviar, pare ou
retome o trabalho não concluído e salve um relatório de tarefa com atribuição
em Artifacts. Rotas HTTP locais podem executar explicitamente duas ou três
solicitações independentes por vez; o servidor compatível pode colocá-las em
fila. O Apple Intelligence usa execução serial. Um lote parcial nunca é reexecutado automaticamente, e relatórios incompletos nunca são sintetizados automaticamente. Uma nova tentativa verifica a rota paralela e o perfil originais.

Transferências sequenciais habituais e conversas privadas com colegas de equipe
continuam disponíveis. Em revisões de equipe estruturadas, a nova tentativa
preserva os perfis e os modelos originais de cada turno. Se a função, as
instruções ou o modelo efetivamente selecionado de um colega cujo trabalho ainda não terminou mudou, restaure essas escolhas ou inicie uma nova revisão. A transferência sequencial habitual pode usar os perfis e os modelos atuais para o trabalho não
concluído, então inspecione a atribuição do relatório antes de comparar
execuções. [Guia de fluxo de trabalho do MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Sala de equipe do MiniChips com três colegas de equipe selecionados, um plano de revisão independente e uma tarefa em rascunho" />
  <br /><sub>Plano de revisão do MiniChips com texto de tarefa sintético e rótulos de modelo local.</sub>
</p>

### Programação com evidências

Experimente o **Code** (⌘6) a partir de um chat novo. **Create practice
project…** oferece dois pequenos desafios em Python. Escolha **Count pages**,
revise cada arquivo em uma pasta temporária e depois escolha **Review guided
repair**. Onze registros em páginas de cinco devem ocupar três páginas.
Examine a execução de referência para ver onde o código original perde um.

Para a sua própria pasta de confiança, abra **More → Code → Guided coding
task**.

1. Escolha o projeto, os arquivos existentes relevantes e uma verificação compatível, identificada pelo nome.
2. Revise o comando exato e aprove uma execução inicial de referência.
3. Prepare alterações ou permita que o modelo local proponha substituições
   usando apenas os snapshots de código revisados e um trecho dos resultados reais dos testes.
4. Revise cada diff. Para propostas em Python elegíveis, **Test a copy…**
   permite executar um teste unitário protegido no processo restrito incluído no pacote antes
   de escrever. Você pode voltar ao editor ou aplicar a edição
   explicitamente.
5. Aprove separadamente a execução de verificação. Inspecione o código de saída real e se o executor informou que os testes foram executados. Uma verificação por nome não é validada se nenhum teste correspondente for executado ou se a contagem de testes na saída não for confirmada. Se ela falhar, há até três rodadas de reparo
   controladas pelo proprietário, quando os resultados dos testes justificarem.

**Save checkpoint… → Minimal JSON** registra contagens de arquivos e
resultados observados, sem comandos, caminhos, registros, objetivos ou texto do
projeto. **Preview receipt…** mostra o mesmo resumo que o app complementar para iPhone pode ler offline. A exportação descreve uma execução passada e não concede autorização para executar, editar ou parear.

As configurações específicas do Code permitem ajustar o tamanho da fonte, as
cores do realce de sintaxe, a coluna de números de linha e o recuo padrão sem alterar os
bytes do projeto.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Configurações nativas do Code, com controles de tamanho da fonte, coluna, sintaxe e recuo" />
  <br /><sub>Preferências do editor Code nativo, capturadas com código-fonte sintético.</sub>
</p>

O espaço de trabalho nativo do Code inclui abas, código-fonte com realce de sintaxe e um editor da cópia de trabalho com números de linha, Find, recuo e
funções nativas de desfazer e refazer. Salvar a cópia de trabalho abre um diff exato; o projeto não é alterado sem autorização. Uma Guided task pode solicitar um teste
nomeado, revisado explicitamente, ou uma observação isolada do Python que atenda aos requisitos,
antes de apresentar um reparo.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Espaço de trabalho nativo do Chipmunk Code mostrando Guided coding task, abas de arquivo, código-fonte com cores de sintaxe e controles de revisão explícitos" />
  <br /><sub>Espaço de trabalho nativo do Code real, capturado com código-fonte sintético descartável.</sub>
</p>

O Code também inclui a criação exclusiva de um arquivo de código/texto
revisado em uma pasta de projeto existente, navegação por diagnósticos
reconhecidos e recuperação e reversão de alterações em vários arquivos por meio de um registro,
enquanto as versões salvas dos arquivos ainda corresponderem.

O registro de edições permite recuperar versões exatas e desfazer alterações salvas. A recuperação de uma Guided task salva a configuração revisada do objetivo, caminho e runner, comprovantes com escopo limitado e impressões digitais dos arquivos; restaurar uma configuração ainda exige uma nova revisão de código
e uma nova execução de referência. Nenhuma aprovação anterior é reutilizada. **Plan**
solicita apenas candidatos revisados, com prévia explícita do código.
**Git history** oferece comparações somente leitura de commit/branch locais e
resumos de tamanho limitado para copiar, sem código-fonte. **Working changes** suporta
separadamente uma retirada revisada da área de preparação (unstage), restrita ao índice, e a reversão exata das alterações salvas, sem alterar os arquivos em disco. **Project Search** permite navegar pelo texto ou pelos símbolos de uma versão específica.

Nada é aplicado ou reexecutado apenas porque um modelo sugere. O executor de verificações usa comandos predefinidos compatíveis, não comandos de shell arbitrários
gerados pelo modelo. Os scripts do projeto executam com as permissões da sua
conta; execute verificações apenas em projetos de confiança. Revise as mudanças e
os resultados dos testes você mesmo.

As verificações de Gradle e Maven exigem um JDK local compatível e um runner
executável ou um wrapper de projeto suportado. As verificações de Rust e Go usam
configurações de dependências off-line; pytest exige um runner instalado e uma
configuração explícita da raiz. Os comandos predefinidos .NET VSTest e build-only exigem um manifesto inequívoco na raiz do projeto e dependências previamente restauradas. As opções de execução off-line não são um sandbox de rede; o código de compilação e a inicialização do script de encapsulamento mantêm as permissões da conta do Mac.

[Guia de programação com tarefa real](../../../docs/Coding-real-task-guide.md) ·
[Roadmap atual e plano de benchmark](../../../docs/ROADMAP-delivery-audit.md) ·
[Fixtures de comparação de programação reproduzíveis](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

A implementação atual adiciona **Subagents** no Code para uma revisão guiada
de snapshots de código selecionados explicitamente (até seis arquivos,
48 KB). Escolha 2–6 papéis de revisor diferentes, inspecione o código-fonte e o número proposto de chamadas e aprove a revisão limitada. Cada papel recebe
contexto independente. O Apple Intelligence executa em série; escolha
explicitamente um lote de dois ou três colaboradores em uma rota HTTP local
compatível. O servidor pode colocar as solicitações em fila. A síntese
opcional acontece somente depois que todos os colaboradores exigidos tiverem
sucesso. Pare a revisão ou salve o resultado atribuído em Artifacts. Até 24 relatórios com escopo definido são salvos localmente como pontos de controle, com estados de concluído ou interrompido. É possível inspecioná-los, renomeá-los, excluí-los e exportá-los explicitamente para Artifact, sem reexecução automática. Os Subagents não executam
testes, editam arquivos, chamam ferramentas, enviam mensagens nem fazem
operações de escrita externas. Testes com dados locais de referência e uma tarefa real de revisão e
síntese no dispositivo da Apple verificaram as chamadas independentes e a
transferência de artefatos. As conclusões do modelo ainda precisam de
verificação humana. Revisões paralelas fornecem fluxos separados e pontos de controle parciais persistentes, não uma nova tentativa automática nem garantia
de velocidade. Isso não é programação autônoma nem prova de paridade com
OpenCode/Grok.

## Opções de modelos

| Fonte do modelo | Configuração | Onde a inferência é executada |
| --- | --- | --- |
| Apple Intelligence | Selecione Apple Intelligence no seletor de modelos quando disponível. | O modelo de sistema da Apple no dispositivo, no Mac |
| Modelos locais compatíveis | Conecte um servidor compatível com OpenAI em loopback (por exemplo, oMLX, Ollama ou LM Studio) e escolha um modelo. | O servidor local que você escolheu |
| API da OpenAI / Anthropic / Gemini / Grok | Forneça sua própria chave de API e revise cada solicitação de nuvem proposta. Opcionalmente, guarde a chave neste Mac no Keychain; reconecte explicitamente. | O provedor externo escolhido; pode haver custos |

O Chipmunk tem fluxos de trabalho verificados com oMLX/Qwen local e com o modelo da Apple no dispositivo. A compatibilidade de servidor, modelo e ferramenta depende do
runtime selecionado; a tabela não implica que todo modelo ou configuração tenha
sido validado. As solicitações de nuvem são opcionais, e não há troca
automática da inferência local para uma rota paga. As rotas de texto
opcionais do Gemini e do Grok e o fluxo de trabalho de armazenamento de chaves por provedor são
verificados por transportes sintéticos locais, não por contas pagas reais.
Assinaturas de chat não conferem acesso à API automaticamente.

**Uso da Apple no dispositivo:** a Apple documenta
[a ausência de cobrança de inferência por solicitação](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
para o modelo local, sem um limite fixo publicado de mensagens em primeiro plano. [As condições do sistema podem limitar a taxa de execução](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Nenhuma chave de API separada é necessária para a opção de usar o modelo da Apple integrado ao Chipmunk. Ela exige macOS 26 ou posterior, um Mac compatível, o Apple
Intelligence habilitado e seus recursos de idioma prontos. O tamanho do
contexto, o suporte de idioma, a disponibilidade do modelo, os recursos do
sistema e a concorrência ainda impõem limites. Isso não é contexto ilimitado
nem geração ininterrupta garantida, e o Chipmunk não usa a rota
Private Cloud Compute da Apple para esse recurso.

[Detalhes de configuração de modelo, credenciais e
cobrança](../../../docs/User-guide.md#model-choices)

Abra **More → Stats** (ou `/stats`) para ver as contagens registradas pelo
Chipmunk, o uso real de tokens quando um provedor o informa e um limite móvel
de solicitações que você pode escolher. Cotas desconhecidas do provedor ou
horários de renovação da cota permanecem desconhecidos; mudar o limite do
app não muda uma assinatura externa, uma fatura nem um limite do provedor.

## Plugins

As extensões usam permissões explícitas por projeto e conexões de serviço.
Operações de escrita revisadas exigem uma permissão distinta da busca e são decisões de uso
único.

| Integração | Fluxos disponíveis |
| --- | --- |
| GitHub | Pesquise issues/PRs e revise diffs; criação de issue revisada e comentários em issue/PR por uma conexão autorizada da CLI do GitHub. |
| Gmail | Pesquise threads; revise e crie rascunhos ou confirme explicitamente um e-mail de um único destinatário com um token manual autorizado. |
| Slack | Pesquise mensagens permitidas; revise e publique uma mensagem avulsa em um canal existente e não compartilhado ao qual você pertence. |
| Linear | Pesquise issues; revise e crie uma issue em uma equipe autorizada. |
| Sentry | Pesquise erros da organização; revise e adicione um comentário de issue na organização conectada. |
| Context7 | Consulte documentação e exemplos de bibliotecas. |
| Brave Search | Recupere links e trechos de resultados da web. |

Leia a [tabela de serviços e o guia de
conexão](../../../docs/User-guide.md#plugins) antes de configurar uma conta.
Cada operação de escrita exige uma permissão explícita no projeto, um token existente fornecido pelo proprietário, com as permissões do provedor (ou o login
autorizado da CLI do GitHub), e uma aprovação exata e única. O Chipmunk não
solicita permissões mais amplas automaticamente. Conexões somente de busca
permanecem somente leitura; Brave e Context7 não têm ações de escrita. Envios
em lote, posts em DM/canal compartilhado no Slack, mutações arbitrárias de API,
envio de revisão de pull request e outras operações de escrita não documentadas não são compatíveis.
A validação da conta real do provedor continua separada.

Um adaptador nativo separado, **Plugins → On this Mac · Calendar &
Reminders**, suporta autorização explícita do sistema, revisão limitada da
agenda local e criação de evento/lembrete aprovada individualmente. Ele não
edita nem exclui itens existentes e não cria convites. Contas de calendário
selecionadas podem sincronizar externamente; a permissão do sistema e o comportamento com uma conta real ainda exigem validação. Veja o [guia de
agenda nativa](../../../docs/User-guide.md#native-calendar-and-reminders).

Para as suas próprias extensões, abra **Plugins → Manage custom plugins…**
para registrar um servidor MCP HTTP local em loopback, descobrir as ferramentas
anunciadas, inspecionar o descritor completo e os argumentos JSON exatos e
aprovar explicitamente uma chamada. O caminho do protocolo local é verificado
com um servidor de eco descartável, além de testes com dados de referência. Não é um conector
remoto genérico nem um executor automático de ferramentas; os servidores
personalizados precisam ser iniciados pelo seu proprietário, e as próprias
ações deles podem acessar outros arquivos ou redes. Sem cabeçalhos arbitrários
nem chamadas automáticas de ferramentas.

## Dados, privacidade e permissões

- Rotas locais usam o host que você escolheu e a biblioteca local. Solicitações
  de nuvem e buscas em plugins informam explicitamente seus destinos.
- Vincular uma pasta de projeto não concede ao modelo acesso irrestrito.
  Revise o conteúdo dos arquivos ou os trechos selecionados antes de
  enviá-los.
- O Device Link é vinculado localmente; qualquer acesso remoto exige a sua
  própria conexão privada, uma impressão digital correspondente e uma permissão explícita concedida ao dispositivo.
- O trabalho agendado só é executado enquanto o Chipmunk estiver aberto e o
  Mac estiver disponível.
- A saída do modelo e os resultados de ferramentas não são tratados como
  autorização nem como prova de uma ação concluída.

### Transportar um artifact entre bibliotecas (qualificação pendente)

Use o menu de opções de um artefato para **Export portable artifact…**.
Exporte o título, o tipo e o texto atuais; opcionalmente inclua versões salvas
ou evidências de fontes copiadas. A cópia `.chipartifact` separada não é
criptografada, então revise os campos selecionados e o destino. Em Artifacts,
selecione **Transfer → Import portable artifact…**, revise a prévia e importe
como um novo artifact não vinculado. Artifacts existentes nunca são
sobrescritos, e a cópia não inclui acesso a projeto, pins, identidades locais
nem credenciais de provedor. A exportação em texto simples continua disponível
para editores comuns.

Para uma coleção de documentos relacionados, escolha **Transfer → Export
artifact packet…** e marque explicitamente 2–20 artefatos. Revise o texto
atual e opcionalmente inclua versões salvas, notas de fontes copiadas e relações
entre os documentos marcados; as três opções adicionais ficam desligadas por
padrão. O `.chippacket` não criptografado (limite de 16 MB) não contém IDs,
tags, itens fixados, permissões de projeto nem credenciais locais originais.
**Transfer → Import artifact packet…** faz uma prévia do manifesto e cria
identificadores novos e não classificados para artefatos, revisões e fontes em uma única transação. Somente as relações incluídas são mapeadas novamente
entre essas novas cópias. Esses fluxos de trabalho ainda aguardam a validação final da versão candidata combinada.

### Fazer backup e restaurar uma biblioteca

Use **Settings → Data & backup → Back up** para exportar um arquivo
`.chipbackup` não criptografado. Restaure-o em uma biblioteca separada; escolha
a biblioteca na inicialização e revise os agendamentos restaurados, pausados,
antes de habilitá-los. Mantenha os arquivos de backup privados e nunca os
compartilhe como anexos comuns de bug report. [Instruções de backup,
restauração e recuperação](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Status do projeto

O Chipmunk é desenvolvido de forma independente e validado no momento como versão candidata local para Mac. A implementação inclui componentes nativos em Swift
e o protótipo original Node/web preservado. A etapa mais recente de desenvolvimento inclui dados de teste reais de programação local com saída de testes real e
um fluxo de trabalho de reparo limitado. Isso não representa uma afirmação de superioridade sobre outros produtos nem de compatibilidade universal.

- [Notas de release do preview 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Registro de progresso e verificação](../../../V1_PROGRESS.md)
- [Escopo atual e validação restante](../../../docs/Mac-roadmap-status.md)
- [Auditoria de entrega do roadmap e plano de benchmark competitivo](../../../docs/ROADMAP-delivery-audit.md)
- [Guia de release e reversão do Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link de item único](../../../docs/Mac-Link.md)
- [Notas de teste do protótipo Node original](../../../docs/User-guide.md#original-nodeweb-prototype)

A interoperabilidade com dispositivos físicos, as verificações com contas e provedores reais, a acessibilidade e a distribuição mais ampla ainda precisam ser validados. Para problemas reproduzíveis, use o [template de bug
report](../../../.github/ISSUE_TEMPLATE/bug_report.md). Remova dados sensíveis dos registros e nunca inclua credenciais, chats privados nem códigos de
pareamento.

## Por que comecei o Chipmunk

Comecei o Chipmunk depois de executar modelos locais no meu Mac Studio e
me conectar a eles a partir do meu MacBook. O fluxo de trabalho exigia configuração
separada, um túnel e uma CLI, e eu não conseguia continuar a mesma conversa no
meu telefone de forma confiável. Eu queria um só lugar para perguntas comuns,
assistência pessoal e projetos, sem ter que refazer essa configuração cada
vez. O Chipmunk é minha tentativa de integrar essas ferramentas em um único espaço de trabalho.

## Atribuição de desenvolvimento

As contribuições do Claude Code ao Chipmunk são feitas com meus modelos de IA
hospedados localmente. O Claude Code é a ferramenta usada para trabalhar com
esses modelos.

Donghui Kim define a direção do produto. Contribuições de IA são reconhecidas
por crédito de coautoria somente quando Donghui solicita explicitamente. O
crédito de coautoria não é adicionado por padrão. O desenvolvimento e a
verificação são documentados no [registro de
progresso](../../../V1_PROGRESS.md).

## Licença

[MIT](../../../LICENSE)

<sub>Traduzido do commit de origem em inglês <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; os documentos em inglês são canônicos.</sub>
