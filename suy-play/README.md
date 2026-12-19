# Suy Play

Widget/painel de controle de mídia para o **Noctalia Shell v5**.

## Recursos
- Botões na barra: **anterior**, **play**, **pause**, **próxima**
- Miniatura (art/thumbnail) da mídia atual na barra (quando disponível via MPRIS)
- Painel com seleção de player, título/artista, miniatura e botão de repetir
- Controle de players **MPRIS** do sistema (apps de música, navegador/abas com mídia, etc.)
- Suporte a player remoto via **KDE Connect** (`mprisremote`) quando disponível

## ID do plugin
`killerwink/suy-play`

## Uso
- Clique na miniatura/ícone na barra: abre o painel
- Use os botões na barra para controlar a reprodução
- No painel: selecione o player e use anterior/play/pause/próxima/repetir

## Observações
- O plugin usa `busctl` + `gdbus` + `python3` (já presentes no sistema) para controlar players MPRIS/KDE Connect.
- O botão de repetir (loop) funciona em players MPRIS que suportam `LoopStatus`.
- KDE Connect depende do plugin MPRIS remoto estar ativo no dispositivo.
