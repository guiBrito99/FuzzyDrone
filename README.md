# FuzzyDrone

Monorepo do TCC: **Controle de Voo Baseado em Logica Fuzzy para um VANT Asa Delta Simples em Missao de Vigia de Borda com Navegacao Orbital por GPS e Telemetria LoRa**.

## Estrutura do Repositorio

- `Documentos/` - Diagramas de arquitetura e geometria do VANT.
- `banco_de_dados/` - Persistencia em SQLite em Java (integrando `java-sqlite-manager`).
- `controlador/` - Dois controladores Fuzzy conjuntos (atitude + navegacao orbital GPS) e logica de override manual.
- `gateway/` - Roteamento entre controlador, banco, controle manual e drone (Gazebo ou LoRa).
- `mapa/` - IHM web para telemetria em tempo real e definicao de coordenadas de orbita.
- `drone_simulacao/` - Modelo SDF da Asa Delta simples, mundos Gazebo e dados aerodinamicos (OpenVSP/VSPAERO).
- `firmware_drone/` - Codigo embarcado ESP32 do VANT (IMU, GPS, LoRa, 3 servos + motor).
- `firmware_controle/` - Codigo embarcado ESP32 do controle remoto DIY (USB Serial na simulacao / LoRa no voo real).
- `conexoes/` - Contratos de dados e scripts de comunicacao entre os modulos.

## Setup Rapido (Windows 11)

    pixi install
    pixi run sim-check