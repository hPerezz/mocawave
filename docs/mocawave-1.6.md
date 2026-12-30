# Mocawave 1.6: como usar

Guia para instalar, analisar as suas músicas, montar um set e levar para o rekordbox.

Na App Store está só a 1.2. A 1.6 é baixada pelo GitHub.

## 1. Instalar

Precisa do macOS 12 ou mais novo, em Mac com Apple silicon ou Intel.

1. Baixe o **Mocawave-1.6.dmg** em [Releases](https://github.com/hPerezz/mocawave/releases/latest) e abra.
2. Arraste o **Mocawave 1.6** para **Applications** e abra o app por lá.
3. Na primeira vez o macOS avisa que não conhece o desenvolvedor, porque esta versão ainda não tem a assinatura da Apple. Feche o
   aviso, abra **Ajustes do Sistema › Privacidade e Segurança**, desça até o fim e clique em **Abrir Mesmo Assim**. No macOS 14
   ou anterior: botão direito no app, **Abrir**, e **Abrir** de novo.

BPM, tom, energia, seções, sets, onda e exportação já funcionam assim.

**Para usar com o Claude ou o ChatGPT**, a ajudante do app, a **Moca**, precisa ser ligada uma vez. Ela já vem dentro do app. Abra
**Ajustes › IA**, clique em **Copiar** e cole o comando no Terminal:

```bash
zsh "/Applications/Mocawave 1.6.app/Contents/Resources/moca/scripts/setup-moca.zsh"
```

Se ele disser que falta o Python, rode `xcode-select --install`, espere terminar e rode o comando de novo.

**Para atualizar:** feche o app, arraste a versão nova por cima e rode o comando de novo. Seus sets e notas ficam.

### Pelo código, para quem desenvolve

Precisa de um Mac com Apple silicon e do Xcode (App Store, aberto uma vez). No Terminal:

```bash
git clone -b mocawave-1.5 https://github.com/hPerezz/mocawave.git
```

```bash
cd mocawave && zsh scripts/mocawave-1.6.zsh
```

O script compila (alguns minutos na primeira vez), instala em `~/Applications/Mocawave 1.6.app` e abre o app. Também
prepara a Moca, a ajudante do app, para **ligar sozinha quando o app precisar**: pode fechar o Terminal, e no dia a dia basta
abrir o Mocawave. Para atualizar: `git pull` e rode o script de novo. Ele só compila quando o código mudou.

Para isso ele cria `~/Applications/Mocawave Moca.app`, sem janela, e um serviço que não abre com o Mac. Se mudar a pasta
de lugar, rode `zsh scripts/setup-moca.zsh`. Para tirar os dois: `zsh scripts/setup-moca.zsh --remove`.

### O que é opcional

Os comandos `zsh scripts/…` deste guia valem na pasta do projeto. Quem instalou pelo .dmg roda antes, no mesmo Terminal:

```bash
cd "/Applications/Mocawave 1.6.app/Contents/Resources/moca"
```

| O quê | Para quê | Como |
|---|---|---|
| Claude ou ChatGPT no Mac | Pedir sets e mudanças pelo chat | Passo 6 |
| Claude Code | Organizar as faixas em pastas inteligentes | Instale em claude.com/claude-code, rode `claude` e entre na sua conta |
| Assinatura do ChatGPT + ffmpeg | Descrição, gêneros, voz e clima de cada faixa, ouvidos por IA | `brew install ffmpeg` e o passo 3 |
| Leitor do rekordbox | Ver as playlists do rekordbox na lateral | `brew install uv`, depois `zsh scripts/setup-rekordbox.zsh` (cerca de 45 MB) |
| Modelos de escuta locais | Níveis de groove e voz, sem chave (o de grave é medido no arquivo e não precisa deles) | `brew install uv`, depois `zsh scripts/setup-ears.zsh` (macOS 15+; os modelos não permitem uso comercial) |

Sem nada disso continuam funcionando: BPM, tom, energia, seções, qualidade do arquivo, montar o set à mão e exportar.
Em **Ajustes › Status** você vê o que está ligado.

## 2. Colocar as suas músicas

Arraste arquivos, pastas ou playlists (`.m3u8`) para **Solte faixas, pastas ou playlists**, no canto inferior esquerdo.
Aceita MP3, WAV, AAC, M4A, FLAC e AIFF. A análise começa sozinha e aparece em **Fila de análise**.

Os seus arquivos não são alterados. Notas e sets ficam no app.

### Incluir em um set ou playlist
Clique com o botão direito numa faixa e escolha **Incluir em**. Dá para usar um set, uma playlist, ou criar na hora em **Novo set…**
e **Nova playlist…**. No set, a faixa vai para o banco. As playlists criadas aqui são suas, não deste Mac: com a cópia na nuvem
ligada, vão para a sua conta e aparecem no outro Mac. Sem a nuvem, ficam guardadas no app. Numa playlist que veio de fora, a faixa aparece só no Mocawave: o arquivo dela não muda. As do rekordbox não recebem faixas.

O **+** ao lado de **Pastas e playlists** cria uma playlist vazia.

### Ordenar a lista
Clique no título de uma coluna para ordenar, e de novo para inverter. **Gênero** já junta gênero, BPM e tom. Com **⇧** apertado, o
clique soma outra coluna, e os números mostram qual vem primeiro. Arrastar faixas só funciona na ordem original.

### Exportar uma playlist
Abra **Exportar**, escolha o destino e confirme a operação. Por padrão, **Local · rekordbox** grava na coleção deste Mac. Para enviar um set ou uma pasta de playlists, use o mesmo seletor. Veja o passo 5.

### Playlists do rekordbox

Na seção **rekordbox** da lateral, clique em **Mostrar playlists**. Vale para o rekordbox 6 e 7, que pode ficar aberto.

- A seção recolhe inteira, e cada pasta também. O botão ↻ lê de novo.
- O Mocawave só lê uma cópia. Nada muda no rekordbox.
- **Criar set** faz um set novo com as faixas da playlist, na mesma ordem.
- **12/50** quer dizer que 12 das 50 faixas podem tocar agora. As outras aparecem apagadas, com o motivo: disco
  desconectado, arquivo que não existe mais ou pasta ainda não adicionada. Para esta última, use **Adicionar pasta…**.
- Os cues do rekordbox não vêm junto.

O leitor é o pyrekordbox, um projeto aberto que não é da AlphaTheta. Uma versão nova do rekordbox pode fazer ele parar de
funcionar; o resto do app continua.

### Serato DJ, Traktor e Engine DJ

Quem não usa o rekordbox escolhe o seu programa em **Ajustes › App de DJ**. A seção da lateral e o botão **Exportar** passam a ser dele. Quem nunca escolheu fica com o rekordbox, se já usa, ou com o programa que estiver no Mac.

| Programa | Na lateral | Ao exportar |
| --- | --- | --- |
| Serato DJ | Os crates, também os dos discos abertos no Mocawave. Smart crates não aparecem | Um crate novo dentro de **Mocawave**, só com a ordem. Feche o Serato antes. Faixas de outro disco ficam de fora |
| Traktor | As playlists e pastas. Na primeira vez, escolha a pasta Native Instruments, em Documentos. Smartlists não aparecem | Um arquivo `.nml` por playlist, com ordem, tom e cues. No Traktor: botão direito em Playlists › Import Playlist |
| Engine DJ | As playlists. As de um pendrive aparecem com ele conectado e aberto no Mocawave | Um arquivo `.xml` com ordem, BPM, tom e cues. No Engine: Import › Rekordbox › Select XML |

- O Mocawave só lê essas bibliotecas. No Serato ele cria crates novos, e nunca altera os que já existem.
- O Serato guarda os cues dentro dos arquivos de música, que o Mocawave não muda. Por isso eles não vão.
- A grade de batidas não vai para nenhum dos três: cada programa faz a sua.
- Os arquivos ficam em `~/Music/Mocawave/Exports/`.
- A importação foi conferida pelo formato dos arquivos, ainda não dentro de cada programa. Teste com uma playlist pequena.

### Encontrar outras versões

Em **Discover › Versões**, informe o artista original e o título de uma música pública. **Buscar versões** consulta o catálogo de sets do The Channel e a Apple Music. Quando o catálogo agrupa um rework com a original, o nome aparece como pista a confirmar. O coração guarda a versão e o link na Wishlist.

Com a Astra habilitada para novas músicas, escreva o estilo desejado e escolha **Incluir web** para procurar também em páginas públicas pelo seu plano do ChatGPT. Os atalhos do SoundCloud e do Bandcamp abrem a busca nesses sites. As versões que você já guardou ficam na Wishlist.

No chat conectado ao Mocawave, experimente “Procura edits deep house de I Will Find, do Vintage Culture com Rooftime, para a abertura do meu set”. Diga quais sugestões quer guardar. A busca não altera a ordem do set.

## 3. Escolher quem ouve as faixas

**Pela assinatura do ChatGPT:** com o app do ChatGPT para Mac instalado e a conta aberta nele, escolha
**Ajustes › IA › Modelo › GPT-6.3 Astra**. O áudio também vai para a OpenAI, usa o limite da sua assinatura e não
cobra por faixa. Quando o limite acaba, o Mocawave avisa quando volta e continua sozinho; seguir com uma chave só se você escolher.
Algumas contas ainda não ouvem áudio. A OpenAI aceita isso em apps que rodam no seu Mac, não em um produto vendido.

**Com uma chave da OpenAI**, para quem prefere pagar por faixa:

1. Crie uma chave em platform.openai.com/api-keys.
2. No Mocawave: **Ajustes (⌘,) › IA › Avançado**. Cole e clique em **Salvar**. **Usar a chave** diz quando ela entra.

- Custa cerca de US$ 0,08 por faixa, uma vez só, cobrado pela OpenAI na sua conta.
- O áudio das faixas vai para a OpenAI.
- Até 200 faixas novas o app ouve sozinho. Acima disso, mostra o preço e espera o seu clique. Dá para mudar em
  **Ouvir sozinho**: até 25, ou sempre perguntar.
- A chave fica num arquivo `.env` deste Mac: em `~/Library/Application Support/Mocawave Moca`, ou na pasta do projeto, onde o git
  o ignora. Não mande esse arquivo para ninguém.

## 4. Montar o set

- **Pelo chat:** conecte o Claude ou o ChatGPT (passo 6) e descreva a noite: duração, estilos, a música da virada e a hora
  dela. O set aparece na seção **Sets** da lateral.
- **De uma playlist do rekordbox:** abra a playlist e clique em **Criar set**.
- **Com uma música:** toque a música, clique em **← Planejar** e escolha **Novo set com esta faixa** em **Outro lugar ou set**.
- **Incluir faixas:** com o set aberto, busque no campo **Buscar faixas para incluir**.
- **Mudar a ordem:** arraste a faixa pela lista. A borda mostra se ela combina com as vizinhas naquele lugar: verde
  combina, laranja é talvez, vermelho não combina.
- **Trocar uma faixa:** passe o mouse na faixa e clique nas setas, ou use o botão direito. Aparecem primeiro
  as que mais combinam; role para ver mais. O play mostra a onda logo abaixo; clique nela para pular.
- **Adicionar antes ou depois:** clique com o botão direito numa faixa e escolha **Adicionar faixa antes…** ou
  **Adicionar faixa depois…**. A lista traz as que combinam com as duas vizinhas.
- **Encaixar uma música nova:** abra a música no player e clique em **← Planejar**. O Mocawave mostra o
  melhor lugar para ela no set aberto, ou no set em que ela mais combina. **Ver lugar** rola até esse ponto e mostra a
  faixa entre as vizinhas, sem mudar nada. **Outro lugar ou set** traz as outras opções, e dá para desfazer.
- **Ponto de mixagem:** cada linha mostra quantos compassos dura a mixagem com a faixa anterior. Passe o mouse para ver
  onde uma entra e a outra está. **1?** em laranja avisa que o "1" do compasso não é certo em uma das duas: ouça antes.
  Para corrigir, toque a faixa, pare em um "1", clique nela com o botão direito e escolha **O "1" é aqui**.
- **Set a partir de playlists:** em qualquer lista, clique em **Criar set** e marque uma ou mais playlists. Você pode levar
  todas as faixas, na ordem em que estão, ou escolher uma duração. Com duração, o Mocawave escolhe faixas de BPM próximo, dá
  preferência às de 4 e 5 estrelas e ordena por energia e tom. O resto espera no banco.
- **Pelo chat:** peça a ideia do set. A IA primeiro junta numa playlist tudo o que combina, sem se prender a tom e BPM, mostra
  para você e só então monta o set, dessa playlist ou de várias.
- **Arquivar:** no botão direito de um set, tira da lista sem apagar. Ele fica em **Arquivados**.
- **Auto Mix:** ligue o botão acima da lista e toque uma faixa do set. Quando ela chega à linha tracejada, a próxima entra
  sozinha, na batida, e os graves passam de uma para a outra no meio da mixagem. A anterior toca até a outra linha
  tracejada, e a contagem embaixo da onda diz quanto falta para cada uma. Se o BPM é diferente,
  a próxima começa no BPM da anterior e só vai para o dela depois que a anterior saiu de vez. Pausar no meio deixa só a
  faixa nova. Durante a mixagem, o resto da faixa anterior aparece por cima da onda da nova, em cores invertidas, baixando junto com o volume.
- **Pedir uma mudança:** escreva no chat conectado, com o Mocawave aberto. Por exemplo: "deixa a abertura mais calma".
- **Banco:** as faixas que você tira esperam ali. **Adicionar** leva a faixa ao ponto do set onde ela
  encaixa melhor, e a cor diz antes se combina. **Sem lugar** mostra o ponto mais próximo, para você decidir.
- O **!** laranja avisa que o arquivo tem qualidade baixa ou picos cortados. Passe o mouse para ver o motivo.
- A cor de cada passagem olha BPM, tom, energia, grave mais fraco, mudança de clima e voz em cima de voz ou de solo.
  Passe o mouse para ver o motivo.
- **Estrelas e comentário:** no player, dê de 1 a 5 estrelas. Com a nota dada, deixe o mouse nas estrelas: abre um menu com o
  comentário e a opção de escrever ou editar.
  Clicar na mesma estrela limpa a nota. Também dá pelo botão direito, em **Nota** e **Escrever comentário…**. As faixas com
  4 e 5 estrelas aparecem com o filtro **Favoritas**, em **Todas as faixas**. Quando o chat monta um set, ele vê primeiro as mais bem avaliadas e lê os
  comentários. Em **Trocar**, a nota desempata entre faixas que combinam parecido. O arquivo de áudio não muda.
- **Passagens:** no set, clique na coluna da passagem (o sinal ao lado de "32 bars") para dizer se ela **funciona** ou **não
  funciona** e escrever por quê. **Ouvir** toca a partir de um pouco antes da passagem, com o Auto Mix ligado. Tocando com
  Auto Mix, a pergunta aparece sozinha embaixo do set assim que a passagem começa. Depois do voto, escreva o motivo na mesma linha. A resposta vale só naquela ordem (A para B),
  em qualquer set, e passa por cima dos números: aprovada fica verde e ganha preferência, reprovada fica vermelha e é evitada.
- **Combina com:** no botão direito, conecte faixas que caem bem juntas, em qualquer ordem. **Procurar uma faixa…** mostra as
  conectadas, a que está no player e sugestões pelo gênero, som, tempo, energia e comentários. As conectadas têm um elo na lista,
  vêm primeiro na busca e sobem em **Trocar**. Quando o set é montado, tendem a ficar perto. Um voto na passagem vale mais que o elo.
- **Detalhes da faixa:** pare o mouse numa linha da lista. Abre um cartão com selo, ano, gênero, som, comentário, sets e níveis.
- **Gênero:** a lista tem uma coluna **Gênero** quando a janela tem espaço. No player, clique no gênero ao lado do artista para
  ver a visão geral da faixa: o que se ouve nela, os níveis e as tags.
- **Ondas das listas:** com a cópia na nuvem ligada, o app busca primeiro as ondas que alguém já leu da mesma gravação e só
  lê o arquivo quando não acha. Elas ficam guardadas no Mac, em números; o desenho é feito uma vez e reaproveitado.
- **Não sugerir para sets**, no botão direito, tira a faixa das próximas sugestões. Ou diga no chat que não gostou.

## 5. Levar para o rekordbox

### Escolher o destino

Feche o rekordbox e clique em **Exportar** no set, na playlist ou na pasta de playlists. O seletor mostra os pendrives USB conectados e atualiza quando você conecta outro. Selecione o destino, clique em **Exportar** e confira a janela de confirmação do Mac.

- **Local · rekordbox** cria playlists na raiz da coleção. O app usa o caminho do áudio para reconhecer faixas e cadastra as que faltam. Ele testa em uma cópia e guarda um backup antes de gravar. Se o nome já existir, escolha outro. Reabra o rekordbox e analise as faixas novas. O app acrescenta cues nas faixas sem marcações e preserva o conjunto inteiro de cues em faixas já marcadas. A contagem mostra quantos pontos novos foram gravados.
- **Pendrive** copia os áudios e cria Device Library e OneLibrary. Se as duas bibliotecas já existem, o app guarda os índices anteriores em `~/Library/Application Support/Mocawave rekordbox/USB Backups/` e acrescenta playlists com nomes novos. Se só uma biblioteca estiver presente, a exportação fica bloqueada. Uma nova exportação pode copiar novamente áudios já presentes no pendrive.
- **Pasta USB neste Mac** gera a mesma estrutura em uma pasta nova em `~/Music/Mocawave/USB Exports`. É uma forma de conferir a exportação sem gravar num dispositivo.

O rodapé da biblioteca mostra a etapa, o tempo decorrido e a contagem de faixas. A barra recomeça em cada etapa. Quando não há uma contagem disponível, a barra fica animada. Clique no rodapé para ver as atividades simultâneas, as faixas em análise e os avisos de importação. Aguarde **Exportação verificada** e confira a playlist, o destino e a quantidade de faixas. Em caso de erro, confira o aviso antes de tentar novamente. Ejete o pendrive pelo Finder antes de desconectar.

Para o XDJ-RR e o CDJ-3000, deixe ativo **FAT32 + WAV**. Esse perfil exige FAT32 no pendrive e usa ffmpeg para gerar cópias PCM estéreo de 16 bits a 44,1 kHz. Reserve cerca de 10,6 MB por minuto no Mac e no dispositivo, mais espaço para os índices. Sem o perfil, o app mantém o formato dos arquivos. O player precisa conseguir decodificá-los.

O exportador USB usa os pontos de entrada, memory cues e hot cues da análise do Mocawave conforme **Ajustes › rekordbox**. O pad A marca a entrada. “IN ?” indica uma entrada incerta. Se não encontrar um tempo de entrada, o app marca o zero da faixa. Um pad cujo trecho não foi detectado fica vazio. As listas exportadas em versões anteriores ficam como estavam. Para testar uma nova cópia, use outro nome de playlist.

O app confere ordem, áudios, os arquivos de análise DAT e EXT e a OneLibrary. No XDJ-RR, confira o carregamento automático de hot cues e o Auto Cue do player. [Orientações da Pioneer DJ](https://community.pioneerdj.com/hc/en-us/community/posts/22979266832537-Cue-points-of-songs-in-rekordbox-exported-does-not-show-in-xdj-rr). Faça um teste no aparelho antes de tocar. No XDJ-RR, selecione a porta USB, abra **Playlists** e confira o nome da lista e a ordem. Carregue uma faixa em cada deck, teste a reprodução e confira a onda e o BPM. Ver os arquivos em **Folder** não confirma a leitura da playlist.

### Exportação por arquivos com cues

Escolha **Salvar arquivos XML e .m3u8** para usar o fluxo anterior, incluindo cues e a opção de nivelar o volume. O M3U8 guarda a ordem. Importe o XML para levar os cues. Cada playlist ganha um XML próprio ao lado do M3U8, além do XML compartilhado. A gravação direta e o USB dispensam os passos abaixo.

Só na primeira vez, nas Preferências do rekordbox:

1. **View › Layout:** ligue **rekordbox xml**.
2. **Advanced › Database › rekordbox xml:** escolha o arquivo que o Mocawave indica em **Como importar ›
   Primeira vez?**, na janela de exportar.

Em cada set:

1. No Mocawave, clique em **Exportar** e depois em **Salvar arquivos XML e .m3u8**. Veja também **Como importar**.
2. No rekordbox, abra **rekordbox xml** na barra lateral, atualize e clique no set em **Playlists › Mocawave**.
3. Selecione todas as faixas, botão direito, **Import To Collection**.
4. Botão direito no set, **Import Playlist**.

**Atenção:** o passo 3 troca os cues que essas faixas já tinham no rekordbox. Para levar só a ordem, pule o passo 3 ou
escolha não levar cues em **Ajustes › App de DJ**. Teste antes com um set pequeno.

Nos players, cada letra quer dizer sempre a mesma coisa. Se a faixa não tem aquele momento, o botão fica vazio:

| Botão | Cor | Nome | O que é |
|---|---|---|---|
| A | verde | IN | Comece aqui |
| B | amarelo | KICK | Entra o bumbo, quando a faixa começa sem ele |
| C | rosa | VOX IN | Entra a voz |
| D | roxo | VOX OUT | Acabou a voz |
| E | azul-claro | SOLO IN | Entra o solo (sax, guitarra) |
| F | azul | SOLO OUT | Acabou o solo |
| G | laranja | BREAK | Primeiro break |
| H | vermelho | OUT | Entra a próxima |

**IN low -2dB** avisa que, com o volume igualado, o bumbo e o baixo dessa faixa são 2 dB mais fracos que os da anterior.
O app mede KICK e o grave localmente. Quando você usa **Analisar** com o Astra, ele procura também voz e solo
na mesma chamada que envia o áudio para a OpenAI. O Mocawave aproveita stems compatíveis já salvos no Mac
para conferir a voz e o bumbo. Essa conferência não inicia uma separação.

Para VOX e SOLO, a entrada vai para o tempo 1 anterior e a saída para o próximo. Se o ponto já cair no 1,
ele fica ali. O app usa a grade atual da faixa. Cues de confiança alta vão sem aviso, os de confiança média
levam **?** para você conferir de ouvido e os de confiança baixa ficam fora da exportação. Sem grade,
o app deixa esses botões vazios.

Faixas antigas mantêm a análise salva. Para buscar os trechos que faltam, abra **Cues › Achar** na janela
de exportar. Essa busca pode enviar o áudio ao Astra separadamente e gerar custo se você usa sua chave.

**Mesmo volume**, na mesma janela, cria cópias em **Música › Mocawave › Same volume** com o volume
igualado e os picos cortados consertados. Seus arquivos não mudam. Cada cópia ocupa cerca de 100 MB, e no rekordbox elas
aparecem como faixas novas.

O tom também vai no arquivo.

O ponto de saída vai com o nome **OUT 16 bars**, e o de entrada, **IN**. Um **?** no fim avisa que o "1" não é certo.

## 6. Usar o Mocawave no Claude ou no ChatGPT

É por aqui que você cria e muda sets conversando. Peça no chat que você já usa, por exemplo:

- "Faz um set de 2 horas com a playlist Verão do rekordbox"
- "Separa os stems dessa faixa e gera o MIDI do baixo"
- "Quais faixas minhas cabem depois desta?"

Em **Ajustes › IA**, clique em **Conectar** ao lado de **Claude** (vale para o Claude Code e o Claude para Mac) ou de
**ChatGPT** (vale para o Codex e o ChatGPT para Mac; precisa do Codex instalado). Para outro chat que funcione no Mac, clique em
**Copiar instruções** e cole como mensagem.

Depois comece uma conversa nova, com o Mocawave aberto. Se o Claude para Mac estava aberto, feche e abra de novo.

- O ChatGPT e o Claude **na web ou no celular** ainda não funcionam: eles não alcançam o seu Mac.
- A lateral lê uma cópia. O botão **Exportar** abre o seletor de destino do passo 5. Pelo conector local, também dá para gravar direto conforme descrito abaixo.
- O chat não apaga sets nem altera os seus arquivos de música. Mudanças num set podem ser desfeitas pelo próprio chat.
- Se algo custa dinheiro, o chat recebe o preço e só continua com o seu sim.

### Gravação direta pelo chat no Mac (experimental)

Com o leitor instalado, abra uma conversa nova no conector atualizado. Para consultar, o rekordbox pode ficar aberto.
Peça “mostre as faixas com 4 estrelas ou mais entre 120 e 124 BPM”, “o que toquei na última sessão?” ou “liste as playlists do meu pendrive”.

Para **criar uma playlist** ou **acrescentar faixas ao fim** de uma lista comum, feche o rekordbox. Por exemplo, “crie no rekordbox a playlist Abertura com as faixas deste set, na mesma ordem”. As músicas já precisam constar na coleção do Mac. Confira a prévia com os títulos e o destino. A gravação só ocorre ao clicar em **Gravar** no Mac. Reabra o rekordbox e atualize a lateral do Mocawave com ↻.

A prévia usa uma cópia. A gravação exige que a coleção continue igual, bloqueia a sincronização automática sinalizada pelo índice e guarda os dois arquivos anteriores em `~/Library/Application Support/Mocawave rekordbox/Backups/`, em uma pasta por operação. O banco e o índice XML são gravados separadamente. Se a conferência falhar, mantenha o rekordbox fechado e confira o backup indicado antes de tentar de novo. Guarde também um backup completo pelo rekordbox. Esta função não altera cues, não apaga faixas e não edita listas inteligentes.

### Exportação USB pelo chat (experimental)

Para instalar o exportador opcional a partir do código, rode `zsh scripts/setup-rekordbox-usb.zsh`. O script verifica o pacote do [rbx-cli 1.13.0](https://github.com/tainakanchu/rbx-cli/releases/tag/v1.13.0). O leitor continua necessário.

- Peça “exporte as playlists Abertura e Pico do rekordbox para uma pasta nova no Mac”. A pasta fica em `~/Music/Mocawave/USB Exports/`. Ela contém os áudios e os índices Device Library e OneLibrary.
- Ou peça “exporte essas playlists para o pendrive”. Use um USB FAT32 ou exFAT gravável. Selecione todas as playlists desejadas na mesma operação. Confira o destino e confirme no Mac, com o rekordbox fechado. Aguarde o fim e ejete pelo Finder.
- Para acrescentar playlists, o pendrive precisa ter as duas bibliotecas. O app faz um backup dos índices no Mac e recusa nomes já usados na raiz.

O conector verifica os arquivos, os índices e a ordem. Não há garantia de que todos os cues, grids, codecs ou aparelhos sejam compatíveis. Teste no player antes de tocar ao vivo.

### Organizar o rekordbox e o USB pelo chat

Para conferir a ordem e os arquivos disponíveis em várias playlists de uma vez, peça um inventário.
Use `playlist_inventory` no Mocawave, `rekordbox_playlists(inventory=true)` no Mac ou
`rekordbox_usb(device=…, inventory=true)` no pendrive. Escolha o dispositivo antes com `rekordbox_usb()`.
Ao mudar de página, passe a mesma `version`. Se a seleção mudou, comece de novo na primeira página.
Essas consultas não exportam arquivos nem autorizam gravações.

#### Atualizar cues sem reenviar uma playlist

Peça “mostre uma prévia só dos pads C e D de uma faixa no MEU_PENDRIVE”. O chat pode consultar
`cue_candidates` para ver os pontos da análise salva. A consulta usa a grade atual em cache e stems disponíveis.
Ela não chama o Astra nem cria stems. Uma faixa sem grade atual fica fora da sincronização.

1. Com o Mocawave aberto e o rekordbox fechado, use `rekordbox_sync_cues` com `device` igual a `local`
   ou ao ID do pendrive. Selecione de 1 a 200 IDs `t` em `tracks` ou informe `since` com data, hora e fuso
   da análise, como `2026-12-28T18:00:00-03:00`. A primeira chamada omite `preview`.
2. Use `slots=["C","D"]` para voz. Sem filtro, entram todos os hot cues propostos e até dez memory cues
   por faixa, contando os já existentes. Pads ocupados e loops permanecem. Confira os pontos com **?** de ouvido.
3. O chat mostra as cópias idênticas pelo conteúdo do arquivo. Para restringir a uma delas, informe em
   `targets` os IDs `rb` ou `ut` da prévia e gere outra prévia. Um WAV convertido de outro formato,
   ou um arquivo com tags diferentes, pode ficar de fora mesmo se o nome for igual.
4. Após aprovar, repita os mesmos parâmetros com o token em `preview` e confirme **Gravar** no Mac.
   Se a biblioteca ou a seleção mudar, confira a nova prévia. Mac e pendrive exigem confirmações separadas.

O USB precisa das duas bibliotecas compatíveis. O Mocawave guarda os arquivos afetados em
`~/Library/Application Support/Mocawave rekordbox/USB Backups/` e atualiza os blocos de cues e OneLibrary.
Áudios, playlists, grades, ondas e a preferência de carregamento automático ficam preservados.
Se `hotCueAutoLoad` estiver desligado, confira o carregamento dos pads no player. Mantenha o USB conectado
até a confirmação. Em caso de interrupção durante a troca dos arquivos, confira o backup antes de repetir.

#### Mudar a organização

Feche o rekordbox para alterar a biblioteca. A prévia simula cada destino separadamente em cópias. Confira as listas antes de confirmar no Mac. Uma gravação no Mac e outra no pendrive são operações independentes. O backup cobre os índices, sem copiar o áudio.

- Peça “mostre meus pendrives e as playlists do MEU_PENDRIVE”. A ferramenta `rekordbox_usb` mostra o identificador do dispositivo, os ids de playlist `u` e, ao abrir cada uma, os ids de faixa `ut`. No Mac, `rekordbox_playlists` usa `r` e `rb`.
- Peça “simule arquivar a raiz em _2026 e criar GENRE e Momentos no Mac e no MEU_PENDRIVE”. Use `rekordbox_organize` com `archive` e `folders`. A estrutura e os nomes anteriores permanecem dentro da pasta de arquivo. Os áudios ficam no lugar.
- Para dividir a coleção entre `_2025` e `_2026`, use `moves` em vez de arquivar a raiz inteira. Cada item recebe o id de uma pasta ou playlist comum em `playlist`. Use `folder` para escolher a pasta de destino e `new_name` para renomear. É possível fazer as duas coisas juntas. A pasta leva todas as suas subpastas e playlists. A prévia mostra os caminhos de origem e destino.
- Omitir `folder` mantém o item onde está. Uma string vazia o leva para a raiz. Os caminhos são resolvidos na ordem dos movimentos. Use cada id uma única vez. Depois desses movimentos, o Mocawave cria as pastas e playlists solicitadas. Listas inteligentes só acompanham a pasta que as contém ou o arquivamento da raiz.
- Para gerar listas por gênero, use `by_genre` com um caminho como `2027/01 Genres`. As faixas das playlists comuns entram uma vez por gênero. Cada biblioteca usa suas próprias tags, inclusive quando as bibliotecas do mesmo USB têm faixas diferentes. Use `genre_map` para agrupar variações do mesmo gênero. Faixas sem tag vão para **Sem gênero** por padrão.
- Para Momentos, defina os critérios no chat. Por exemplo, “proponha Abertura, Pico e Encerramento a partir da energia e do BPM. Mostre a ordem e aguarde”. Em `playlists`, cada item recebe `folder`, `name` e a sequência de ids em `tracks`. Caminhos como `2027/Momentos/Abertura` criam subpastas.
- `rekordbox_delete_playlist` apaga uma única playlist comum. Confira o nome, destino, id e quantidade. A gravação exige o token da prévia, o nome exato em `confirm_name` e o botão **Apagar playlist** no Mac. Os arquivos e as faixas da coleção permanecem. Pastas e listas inteligentes ficam protegidas.
- Para exportar uma playlist ou pasta do Mocawave, use `export_to_device` e acompanhe com `export_status`. Esse status mostra a última exportação do app na sessão. Para uma playlist já no rekordbox, use `rekordbox_export_usb` e, após aprovar a prévia, `background=true` para receber um id de tarefa e acompanhar em `rekordbox_export_status`. Confira a confirmação no Mac antes de sair. Aguarde o resultado verificado e ejete pelo Finder.

## 7. Ajustes

**Geral** tem idioma (inglês ou português; feche e abra o app para trocar), tema claro ou
escuro, a notação do tom, Camelot (8A) ou notas (Am), e a **onda** do player:

- **3 bandas:** azul é o grave, laranja o médio e o miolo claro o agudo.
- **RGB:** uma cor só por trecho, conforme o som que domina.
- **Uma cor:** só o volume.

O que já tocou fica mais apagado. A tira embaixo da onda mostra as seções; clique numa para ir ao começo dela.

## Conta e nuvem

Sem conta, tudo funciona e fica guardado só neste Mac. Com uma conta, uma cópia vai sozinha para a nuvem.

1. Ligue a Moca (passo da **Moca**, um comando no Terminal, uma vez só).
2. Abra **Ajustes › Nuvem** e escolha **Este Mac e a nuvem**.
3. Clique em **Criar conta**. Preencha o convite que você recebeu, o nome de usuário, o e-mail e a senha.

- **Só seu:** sets, tags, estrelas, comentários e playlists.
- **De todos que usam a nuvem:** título, artista e análises das faixas, e os stems e MIDI feitos a partir delas. Assim ninguém analisa a
  mesma gravação duas vezes. Os arquivos de música nunca são enviados.
- As playlists aparecem no outro Mac em que você entrar. Os sets ficam guardados na nuvem, mas ainda não voltam sozinhos.
- Faixas em M4A ou AAC ainda não entram na cópia.
- Ainda não dá para recuperar a senha por e-mail. Guarde bem.
- **Convidar:** quem pode convidar vê **Convidar amigos** nessa mesma página. Cada convite vale para 10 pessoas, por 30 dias.

## Ainda não faz

- **Em breve**, só anunciado no app: contas (Beatport, Spotify, SoundCloud e outras) e sugestões de fora da biblioteca.
- A tela de análise, stems e MIDI ainda está em inglês.
- Usar o Mocawave pelo ChatGPT ou pelo Claude na web e no celular.
- Separar stems e gerar MIDI dependem de serviços que não vêm no app nem neste repositório.
- O **Discover** e a cópia na **nuvem** precisam de uma conta, e conta é por convite. Quem monta o app a partir do código precisa também
  do endereço de uma nuvem, em `MOCAWAVE_CLOUD_URL` e `MOCAWAVE_CLOUD_KEY` no `.env`.
- A importação no rekordbox foi conferida pelo formato do arquivo, não com um set importado de verdade.

## Se algo der errado

| O que aparece | O que fazer |
|---|---|
| A Moca não responde | Em **Ajustes › IA**, clique em **Ligar a Moca**. Se não ligar, rode `zsh scripts/setup-moca.zsh`. O motivo fica em `~/Library/Logs/Mocawave/moca.log` |
| O copinho se mexe ou cai sem parar | Corrigimos um defeito assim no build 88. Feche o app, rode `git pull` e o script de novo. Se continuar, mande um vídeo e a versão do macOS |
| "Quit Mocawave 1.6 first" | Feche o app e rode o script de novo. Há uma versão nova para instalar |
| O chat diz que o Mocawave está fechado | Abra o app e peça de novo. Se mudou a pasta do projeto de lugar, conecte outra vez em **Ajustes › IA** |
| O chat lê o rekordbox, mas não encontra `rekordbox_organize` | Se `rekordbox_playlists` mostra `folder_management`, a ferramenta já está instalada. Abra uma nova conversa ou reconecte o MCP do Mocawave para atualizar a lista de ferramentas. |
| As faixas não ganham descrição | Veja **Ajustes › Status**: falta o Claude, o ffmpeg ou os modelos |
