# Mocawave 1.4 · Estudar uma referência

A primeira entrega precisa responder a uma pergunta de estúdio. Em que momento o baixo abre espaço para o kick e o que muda na volta do drop?

A main permanece em 1.2 para a revisão. A base interna 1.3 (11) está em omaya/stem-midi, commit 600cd2b. Desenvolvimento em codex/mocawave-1.4. Antes de distribuir um teste da 1.4, separar nome, identificador, preferências e diretório de instalação da 1.3. Sem migração destrutiva do cache.

## Alpha local · build 14

- [Mix](screenshots/1.4-14-mix.png) e [Stems](screenshots/1.4-14-stems.png) usam o mesmo transporte. Os medidores e opções ficam no mascote. O painel mostra as faixas ativas e mantém o áudio original até editar o mix.
- [Key](screenshots/1.4-14-key.png) permite escolher nota e modo. A nota transpõe o áudio quando a referência é conhecida. A troca de modo corrige a identificação da sessão e o código Camelot, sem rearmonização.
- A validação com On My Knees mostrou Vocals, Drums, Bass e Other. O filtro combina média abaixo de −45 dB RMS com pico inferior a 0,05 na escala visual compartilhada. Picos totalmente zerados também são ocultados. Os arquivos originais permanecem intactos.
- Próximos marcos, em ordem de implementação
    1. Spectrum e MIDI independentes, inclusive quando abertos juntos. Medir a altura disponível no Mac e preservar os controles em janelas pequenas.
    2. Seleção de 8 ou 16 compassos, zoom e loop sobre a mesma régua. Validar a troca de abas e o sincronismo após dez repetições.
    3. Comparar MIDI de bateria e baixo com transcrição manual. Pilotar a curva de voz somente para leitura.

## Primeiro corte testável

1. Abrir On My Knees e selecionar oito compassos a 120 BPM (57–64, de 1:52 até 2:08 na grade de referência). Voltar ao mesmo trecho depois de trocar de aba.
2. Alternar Mix e [Stems](https://www.figma.com/design/vpnSnmcJcrxzpxIbp0zD9x?node-id=15-242) durante a reprodução. Em Stems a waveform geral dá lugar às pistas. Preservar posição, loop, zoom e marcadores em uma régua única. Ocultar instrumentos sem sinal relevante, preservando as entradas curtas.
3. Ouvir Drums e Bass juntos e isolados. Mute, solo e ganho ficam na pista. Selecionar uma pista para inspeção não altera o áudio. Abrir [Spectrum e MIDI](https://www.figma.com/proto/vpnSnmcJcrxzpxIbp0zD9x/Mocawave-Design-System?node-id=17-1102) individualmente ou juntos. MIDI acompanha a régua e Spectrum mostra a janela sonora do cursor de reprodução. Fechar um painel preserva o outro.
4. Repetir no build de 2:56 a 3:28 e ouvir a volta do kick. Mostrar quando faltam dados, sem inventar notas. Usar os resultados existentes do RoFormer e do MIDI nesta etapa.

## Frentes e ordem

- **Áudio** — instrumentar início, seek, troca de aba, reabertura do cache e dez voltas de loop. Comparar impulsos conhecidos a 44,1 e 48 kHz no início, meio e fim. Meta proposta de até 1 ms de diferença relativa entre pistas após compensar latência, sem deriva acumulada. Distinguir atraso do arquivo, agendamento e animação do cursor antes de corrigir. O teste offline não comprova sincronismo no player.
- **Interface macOS** — em paralelo, implementar o fluxo acima com o transporte existente. Usar gradiente discreto, vidro nos controles flutuantes e cor por instrumento. Comparar fluidez, CPU e memória com a 1.3 no mesmo Mac, tamanho de janela e faixa. Validar teclado e movimento reduzido. Integrar com áudio antes de liberar. Depois, separar edição da grade de BPM e velocidade de escuta com tom preservado.
- **Análise musical** — construir agora uma referência manual de 16 compassos para medir o MIDI atual. Comparar precisão e cobertura por peça e por altura, com início em ±50 ms e duração medida separadamente. Next to Me para sustentações, Wildfire para falsos positivos e Alive para validar a grade. Revisar com escuta antes de substituir o extrator. [Issue 9](https://github.com/hPerezz/mocawave/issues/9).
- **Dados** — definir primeiro um exemplo local versionado com hash da fonte, stem, posição em amostras, sample rate, mapa de tempo, método, versão, confiança e correções humanas separadas. Validar reabertura offline. Depois, adaptar os serviços locais a tarefas assíncronas portáveis, com cancelamento e cache. Playback e FFT ficam locais. Transferências para R2 dependem de autorização. [Issue 10](https://github.com/hPerezz/mocawave/issues/10).
- **Direção musical** — Brisa valida com Vini se cada observação leva a uma decisão de produção. Para cada trecho, guardar evidência, hipótese e um experimento original no Ableton. Agregar padrões por álbum só depois de comparar faixas. Producer Pal, presets, sample packs e as cinco demos entram após validar o fluxo de referência.

## Próximo experimento · Vocal Viewer

Em Next to Me, mostrar blocos de notas estimadas e a curva contínua da frequência fundamental em uma grade de semitons. Preservar vibrato, slides e desvios dentro de cada nota. Interromper a curva em respirações e trechos sem altura definida. Marcar baixa confiança em dobras e harmonias. Permitir solo, zoom e loop com o transporte comum. Somente leitura. Primeiro validar uma frase por escuta. Letras e análise de timbre são estudos independentes.

## Debug local · build 15

A aba ativa e o cabeçalho compartilham a superfície de vidro cinza. O play fica à esquerda. O mascote animado e os medidores ficam à direita. No modo Stems a forma de onda segue a cor do canal e o fundo segue a seção. O desenvolvimento dos dois painéis simultâneos continua como próximo marco.

O build de desenvolvimento usa Xcode Debug, o identificador da Alpha e a indicação 1.4 DEV. O fluxo atual atualiza a cópia já instalada em ~/Applications/Mocawave 1.4.app. A versão 1.3 usa outro identificador.

Para acompanhar as edições na branch codex/mocawave-1.4, inicie `python3 scripts/watch-local-dev.py` na raiz do repositório. O monitor observa alterações locais após a inicialização, espera os arquivos estabilizarem e executa `/bin/zsh scripts/build-local-dev.zsh`. Só substitui o aplicativo após validar a assinatura do Debug. Consulte ~/Library/Caches/MocawaveDev14/build.log se a compilação falhar.

O app aguarda uma pausa na reprodução e uma janela livre de diálogos antes de reiniciar. O Debug tenta reabrir arquivos acessíveis e recuperar a aba ativa, a posição, o modo Stems e os controles de mix. Seleção visual, popovers e painéis temporários não são restaurados. Ctrl+C encerra o monitor. Ele também sai ao detectar a troca de branch. Não há inicialização automática ao ligar o Mac.
