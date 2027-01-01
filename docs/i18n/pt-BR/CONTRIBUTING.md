# Contribuindo para o Chipmunk

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <strong>Português (Brasil)</strong> · <a href="../id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">Todos os idiomas</a></p>

Obrigado pelo interesse no Chipmunk — um espaço de trabalho de IA local-first
para macOS, com um app complementar para iPhone em desenvolvimento. Este guia
explica como montar uma compilação local, executar as verificações do projeto e levar
uma mudança da ideia ao pull request mesclado.

O Chipmunk é desenvolvido de forma independente, e seu app para macOS está
disponível como prévia pública para avaliação em projetos de confiança, não
como uma versão de produção validada. Quem contribui deve esperar
uma base de código em constante evolução e valorizar mudanças pequenas e bem verificadas
em vez de reescritas de grande porte.

## Formas de contribuir

- **Relate um problema reproduzível** usando o
  [template de bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Proponha um recurso ou uma melhoria** em uma issue descrevendo a
  motivação, o comportamento esperado e como você o verificaria.
- **Melhore a documentação** em `docs/`, o [guia do usuário](../../../docs/User-guide.md)
  ou o [README](README.md).
- **Corrija ou implemente código** no app nativo, no núcleo compartilhado, no
  app complementar para iPhone ou no protótipo Node/web preservado.

Antes de começar um trabalho substancial, verifique as issues existentes para
evitar duplicatas e veja o [escopo atual e a validação
restante](../../../docs/Mac-roadmap-status.md) e o [registro de progresso e
verificação](../../../V1_PROGRESS.md), para que sua mudança aponte para o
roadmap atual em vez de uma área que já mudou.

## Pré-requisitos

A configuração de desenvolvimento testada para o app do macOS é:

- Um **Mac com Apple silicon** com **Xcode completo selecionado** (a cadeia de ferramentas do Swift, o simulador e o `xcodebuild` vêm do Xcode, não apenas das Command
  Line Tools).
- **macOS 13.0** como alvo mínimo de implantação do app. Recursos individuais
  têm requisitos maiores de sistema, hardware ou conexão — por exemplo, o
  Apple Intelligence exige um Mac compatível com macOS 26 ou posterior.
- **Node.js 20 ou mais recente** para executar ou testar o protótipo original
  Node/web.
- **Python 3** somente para ferramentas opcionais, como o download do ambiente de execução Python isolado e os scripts de manifesto de entrada de build.

As compilações do app para Windows e Linux não fazem parte da configuração
verificada atual. O núcleo compartilhado (veja
[Arquitetura](#visão-geral-da-arquitetura)) é organizado de modo que um futuro
núcleo compartilhado em C++ ou Rust possa ficar ao lado ou substituir o núcleo
atual em Swift sem tocar na UI.

## Configuração local

Clone o repositório da organização e compile a partir da raiz do repositório:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Depois, execute o app:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Um perfil novo que atenda aos requisitos seleciona automaticamente o modelo gratuito da
Apple no dispositivo quando disponível, sem servidor, chave de API, conta ou
alternativa automática na nuvem. Para começar com uma biblioteca descartável em vez da sua
real (encerre antes qualquer processo do Chipmunk existente):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

O modo temporário separa os dados do app; ele não é um sandbox do sistema.

## Comandos de build, execução e teste

Todos os comandos abaixo são executados a partir da raiz do repositório.

### App nativo para macOS

```bash
# Compila o pacote Swift e executa os testes unitários. Pular as fixtures de
# comparação de design corresponde aos comandos documentados no guia do
# usuário e no guia de release.
swift build
swift test --skip ZZDesignCompareTests

# O passo de qualificação local usado antes do trabalho de release.
# Adicione --help para fixtures opt-in de layout nativo e de toolchain local.
bash Tools/qualify-local.sh

# Compila o bundle .app com assinatura ad-hoc e o abre.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Alguns testes de streaming em `ChatViewModelOrchestrationTests` são sensíveis à temporização: em uma execução de verificação para este guia, eles registraram falhas
de "time out waiting" na execução paralela padrão de testes, enquanto os 58 casos da mesma suíte passaram com
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`. Se você
vir um conjunto de falhas de timeout nessa suíte, execute-a novamente em série
antes de tratá-las como regressões.

A versão candidata otimizada envolve passos opcionais adicionais: baixar o ambiente de execução Python de versão fixada (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), compilar com `make-app.sh release --candidate` e as verificações de
`Tools/verify-candidate.sh`. Eles dependem da plataforma e da cadeia de ferramentas; o
[início rápido do README](README.md#início-rápido) e o
[guia de versões para Mac](../../../docs/Mac-release.md) documentam a sequência
completa.

### Companheiro para iPhone (opcional)

O app complementar é um projeto Xcode separado. Compile-o sem assinatura e execute
seus testes no simulador:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Substitua pelo nome do dispositivo e pelo sistema de um simulador instalado, se necessário.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Veja [Phone/README.md](../../../Phone/README.md) para detalhes. Instalação
física, assinatura e pareamento com um dispositivo real continuam sendo
passos separados, aprovados pelo proprietário.

### Protótipo Node/web (opcional)

O protótipo original está arquivado em `Legacy/prototype/` e continua sendo testado a partir de lá:

```bash
cd Legacy/prototype
npm start   # executa o host em loopback (node src/host.js)
npm test    # executa node --test tests/
```

As notas de teste do protótipo ficam no
[guia do usuário](../../../docs/User-guide.md#original-nodeweb-prototype).

### Integração contínua

Não há integração contínua paga neste repositório: a verificação é executada localmente, e
fluxos de trabalho que gerariam custos de execução nos runners hospedados pelo GitHub são evitados. Execute
as verificações pertinentes na sua máquina e informe quais tiveram êxito.

## Visão geral da arquitetura

- **`Sources/ChipmunkCore/`** — lógica independente de plataforma: modelos, o
  catálogo de modelos locais, o armazenamento de sessões e os contratos de
  inferência. Hoje, um alvo de biblioteca SwiftUI; projetado para que um núcleo
  compartilhado (C++ ou Rust, ainda uma decisão em aberto) possa ficar ao lado
  ou substituí-lo sem tocar na UI.
- **`Sources/ChipmunkApp/`** — apenas a interface macOS em SwiftUI, mais os
  recursos do app.
- **`tests/ChipmunkCoreTests/`** e **`tests/ChipmunkAppTests/`** — testes
  unitários da lógica do núcleo e da orquestração dos view-models por meio do
  `ChatViewModel`, `SessionStoring` e `OMLXClient` reais.
- **`Phone/`** — o projeto Xcode do app complementar para iPhone, com seus próprios testes de contrato e de referência visual em `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  o protótipo original Stage-0 Node/web, arquivado deliberadamente. Seus
  arquivos e comportamento informam a migração; não os exclua nem os
  substitua sem discutir o plano.
- **`Tools/`** — scripts de build, assinatura, qualificação e verificação
  (shell e Python), incluindo `make-app.sh`, `qualify-local.sh` e
  `verify-candidate.sh`.
- **`docs/`** — guias e registros: o [guia do usuário](../../../docs/User-guide.md),
  [release e rollback](../../../docs/Mac-release.md),
  [status do roadmap](../../../docs/Mac-roadmap-status.md),
  [Python isolado](../../../docs/Isolated-Python.md) e mais.
- **`.github/ISSUE_TEMPLATE/`** — o
  [template de bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md).

O pacote é compilado com o Swift Package Manager (não com um `.xcodeproj`
feito à mão), para que o app seja compilado sem interface com `swift build` e
`swift test`.

## Convenções de código

- **Mudanças pequenas e revisáveis.** Uma mudança significativa por pull
  request, com entradas e critérios de aceite claros. Faça commits frequentes
  no branch de feature em vez de produzir um único commit grande.
- **Mantenha a UI de plataforma separada da lógica compartilhada.** Nova
  lógica que não depende de SwiftUI pertence ao `ChipmunkCore`; mantenha o
  `ChipmunkApp` focado na interface.
- **Siga o estilo do código existente.** Arquivos Swift usam a nomenclatura e a
  organização existentes de sua área; o protótipo Node mantém seu estilo
  simples de módulo ECMAScript. Mensagens de commit são resumos curtos no
  imperativo, por exemplo "Fix workspace navigation" ou "Add the Chip local
  chat prototype".
- **Adicione ou atualize testes com mudanças de comportamento.** Testes do
  núcleo e dos view-models ficam em `tests/`; o companheiro tem seus próprios
  testes em `Phone/Tests/`. Teste pelo workflow normal do usuário quando
  prático.
- **Mantenha os dados fora do repositório.** Nunca faça commit de transcrições
  de sessão, dados pessoais de chat, segredos, arquivos de modelo nem backups
  de biblioteca. O diretório `/data/` em tempo de execução, `.build/` e
  `node_modules/` são ignorados pelo Git.
- **Remova dados sensíveis das evidências.** Em issues e comentários, remova nomes,
  caminhos, endereços de e-mail, informações de conta, credenciais, códigos de
  pareamento e detalhes do repositório privado. Use texto inventado e um
  projeto descartável sempre que possível.
- **Relate com honestidade.** Não diga que um teste, um build ou uma
  verificação passou a menos que ele tenha sido executado e passado; nomeie as
  checagens que você realmente executou e as que permanecem não verificadas.

## Fluxo de branch e pull request

Todas as mudanças chegam ao `main` por pull requests: o ruleset
**Protect Main** do repositório exige um PR para cada mudança no branch padrão
e bloqueia
a exclusão de branches e os force pushes ali.

1. **Abra ou encontre uma issue.** Relatos de bug usam o
   [template de bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md);
   propostas de recurso podem ser issues simples descrevendo motivação,
   comportamento esperado e verificação.
2. **Crie um branch com nome claro** a partir do `main`, como `local-chat`,
   `session-menu` ou `fix-streaming`. Nunca trabalhe diretamente no `main`.
3. **Faça commits pequenos e significativos**, inspecionando cada diff staged
   e executando as checagens relevantes localmente (`swift test`, `npm test`
   ou os scripts de ferramenta que você tocou).
4. **Abra um pull request** contra o `main` descrevendo a mudança, a
   verificação que você executou e as limitações restantes. Referencie a issue
   com uma palavra-chave de fechamento como `Fixes #123` quando o PR a resolve
   totalmente; a issue só fecha quando a referência chega ao branch padrão.
5. **Revisão.** O proprietário revisa e mescla PRs no `main`. Pushes para um
   branch aprovado depois do primeiro são de rotina; force pushes exigem
   aprovação explícita. Continue respondendo ao feedback de revisão nos
   threads relevantes.

## Relatos de segurança e privacidade

O Chipmunk mantém os dados pessoais locais: nenhuma credencial, transcrição
nem código de pareamento pertence a issues, commits ou fixtures de teste
públicos. Para possíveis problemas de segurança ou privacidade, contate o
proprietário em privado (como o
[template de bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md)
sugere) em vez de abrir uma issue totalmente pública com os detalhes.

## Contribuições de IA

Ferramentas de IA podem ajudar no desenvolvimento. Quando você contribui com
um assistente de IA:

- **Verifique tudo o que o assistente afirma.** Execute o build, os testes e
  o workflow do usuário, e relate os resultados reais na descrição do PR.
- **Mantenha as mudanças revisáveis.** Peça peças pequenas com entradas e
  critérios de aceite claros em vez de uma única geração grande.
- **Atribuição.** Contribuições de IA são reconhecidas por crédito de coautoria somente quando o mantenedor solicita explicitamente; colaboradores
  não devem adicionar crédito de coautoria por padrão. Veja a seção
  [Atribuição de desenvolvimento](README.md#atribuição-de-desenvolvimento)
  do README para a declaração completa.

## Licença

Ao contribuir, você concorda que suas contribuições são licenciadas sob a
[Licença MIT](../../../LICENSE), a mesma licença do projeto.

## Próximos passos

- [README](README.md) — recursos, início rápido, opções de modelos e
  privacidade.
- [Guia do usuário](../../../docs/User-guide.md) — uso diário, incluindo o
  protótipo original.
- [Status do roadmap do Mac](../../../docs/Mac-roadmap-status.md) — escopo
  atual e validação restante.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — o registro de desenvolvimento e
  verificação.
- [Notas de release](../../../docs/Release-notes-1.0.0.md) — o escopo do
  preview 1.0.0.

<sub>Traduzido do commit de origem em inglês <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; os documentos em inglês são canônicos.</sub>
