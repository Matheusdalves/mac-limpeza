<p align="center"><img src="nativo/icone/icone-256.png" width="128" alt="Ícone do Mac Limpeza"></p>

<h1 align="center">Mac Limpeza</h1>

<p align="center">App de barra de menus para macOS que mostra CPU, memória, disco e bateria ao vivo,<br>
faz as verificações de saúde do Mac, limpa com segurança e alivia o Mac quando ele aperta.</p>

---

## O que ele faz

Na barra de menus aparece `CPU 42%  RAM 5,4 GB  LIVRE 28 GB  [100]⚡`, com uma barrinha de nível em cada item e uma bateria com a porcentagem dentro. Um ⚠️ aparece quando alguma verificação precisa de atenção.

Clicando no ícone, o painel abre com 5 abas:

| Aba | O que tem |
|---|---|
| **Agora** | Processador, memória e disco ao vivo; cartão da bateria (saúde, ciclos, temperatura, carregador); apps que mais gastam memória e CPU, com botão **Fechar** |
| **Verificações** | Espaço livre, pressão de memória, uso médio da CPU (3 min), Spotlight indexando, iCloud sincronizando, saúde da bateria, tempo ligado, programas que iniciam sozinhos, idade da última análise e parte oculta do macOS. Cada item tem um botão de ação |
| **Limpeza** | Caches e restos de apps desinstalados, com caixinhas → **Mover para o Lixo** → **Esvaziar o Lixo** |
| **Espaço** | Para onde vai o disco, por categoria, com os maiores itens e atalho para o Finder |
| **Alívio** | Modo Alívio: entra em ação com CPU acima de 90% por 3 minutos ou com memória em pressão alta |

### Modo Alívio

| Nível | Começa | O que faz |
|---|---|---|
| 1. Aviso inteligente | ligado | Notificação com o app que mais pesa e um botão **Fechar** (no máximo 1 a cada 10 min) |
| 2. Prioridade automática | desligado | Apps em segundo plano passam a ceder a vez (`setpriority` em modo background). Não fecha nada e volta ao normal quando o Mac alivia ou quando você abre o app |
| 3. Fechar automático | desligado | Fecha, um por vez, apps de uma lista escolhida por você que estejam sem uso há X minutos |

O Modo Alívio **nunca** mexe em Logic, MainStage, GarageBand, REAPER, Waves, IK Multimedia, Native Instruments, Ableton, Finder ou Claude, nem no app que está na frente. Tudo o que ele faz fica registrado num histórico.

## Segurança

- A limpeza só oferece **caches e restos de apps desinstalados**. Nunca mexe em sistema, OpenCore, plugins de áudio ou nos seus arquivos.
- Tudo vai para o **Lixo** antes, e cada passo pede confirmação.
- A análise do disco **só lê**; não apaga nada.
- O app usa ~20 MB de memória e menos de 1% de CPU.

## Instalar

### Com o instalador (recomendado)
1. Baixe `MacLimpeza.dmg` na página **Releases** do repositório.
2. Abra o arquivo e arraste **Mac Limpeza** para a pasta **Aplicativos** na mesma janela.
3. Na primeira vez, clique com o botão direito no app → **Abrir** → **Abrir**. O app não é assinado pela Apple, então o macOS pede essa confirmação uma vez.
4. Se aparecer, permita as notificações e, ao esvaziar o Lixo pela primeira vez, permita controlar o Finder.

### Compilando
O app é universal (Intel e Apple Silicon). Precisa das ferramentas de linha de comando do Xcode (`xcode-select --install`) e do macOS 13 ou mais novo.

```bash
cd nativo
./compilar.sh
```

O app é instalado em `/Applications/Mac Limpeza.app`. Para só gerar o app e o `.zip` em `nativo/build/`, use `./compilar.sh --sem-instalar`.

Para gerar o instalador `nativo/build/MacLimpeza.dmg`, rode depois:

```bash
./criar-instalador.sh
```

## Estrutura

```
limpeza.py                 motor da análise do disco (Python 3 do macOS); vai dentro do app
nativo/MacLimpeza.swift    o app (SwiftUI, MenuBarExtra)
nativo/compilar.sh         compila, assina (ad-hoc), gera o .zip e instala
nativo/criar-instalador.sh gera o instalador .dmg (janela de arrastar para Aplicativos)
nativo/instalador/         fundo da janela do instalador e o script que o desenha
nativo/icone/              ícone e o script que o desenha
```

Os relatórios da análise ficam em `~/Library/Application Support/MacLimpeza/`.

O motor também funciona pelo Terminal:

```bash
python3 limpeza.py analisar
```

```bash
python3 limpeza.py instalar-agendamento
```

O segundo comando liga um aviso diário às 10h (disco, memória e tempo ligado).

## Licença

MIT. Veja [LICENSE](LICENSE).
