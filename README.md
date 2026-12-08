# Hybrid VI

Launcher experimental para Windows x64, com perfis Series S e Series X, controles gráficos avançados e configuração visual de mouse e teclado.

## Instalar e jogar

1. Baixe e abra `Hybrid-VI-Setup-x64.exe` em **Releases**.
2. Abra o executável e escolha a pasta de instalação. O PowerShell portátil acompanha o instalador.
3. No **Hybrid VI**, escolha na aba **Instalação** a pasta que contém `game_scarlett_master.exe` e clique em **Jogar**. O motor híbrido já vem instalado.

O primeiro uso de cada perfil pode preparar shaders e pipelines locais. As próximas sessões reutilizam o cache compatível. O ZIP da beta 1 oferece somente o launcher.

A instalação do jogo precisa fornecer `bcpack-tables.bin` na raiz ou dentro de `data`. O motor lê essa cópia quando abre o jogo. Se o arquivo estiver ausente, **Jogar** abre um seletor para importar uma cópia local dessa tabela.

O instalador traz o motor híbrido baseado no LARP, shaders substitutos do projeto, Direct3D 12 Agility e PowerShell portátil. A release inclui o código-fonte correspondente do motor sob GPL-3.0-or-later. Use uma instalação de jogo autorizada. DLSS, FSR, DittoSR e a conversão DDS dependem dos respectivos complementos opcionais.

Para relatar problemas, informe a versão do launcher, o perfil Series S ou X, a GPU e a etapa que falhou. Remova nomes de usuário, caminhos pessoais e outros dados privados dos logs antes de compartilhar.
