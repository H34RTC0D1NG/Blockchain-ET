# ArriendoSeguro

DApp de garantía de arriendo en custodia (escrow) sobre Ethereum.
EFT BCY0010 Fundamentos de Blockchain. Autor: Isam Mejias. Docente: Gonzalo Garcia.

## Contenido

- `ArriendoSeguro.sol`: tres contratos (Solidity 0.8.20+): `CLPToken` (ERC-20 de prueba), `UFOracleMock` (oráculo con interfaz Chainlink) y `ArriendoSeguro` (contrato principal).
- `index.html`: interfaz web (ethers.js v6). Tiene modo demostración (simulado) y modo real (MetaMask).

## Cómo desplegar en Sepolia con Remix

1. Instalar MetaMask, cambiar a la red Sepolia y obtener ETH de prueba en un faucet público.
2. Abrir https://remix.ethereum.org, crear `ArriendoSeguro.sol` y pegar el código. Compilar con Solidity 0.8.20 o superior.
3. En "Deploy & Run" elegir "Injected Provider - MetaMask" y desplegar, en este orden:
   1. `CLPToken` (sin argumentos). Anotar su dirección.
   2. `UFOracleMock` con `valorInicial = 3950000` (equivale a 39.500,00 CLP; valor de ejemplo).
   3. `ArriendoSeguro` con:
      - `_arrendador`, `_arrendatario`: dos cuentas distintas de MetaMask.
      - `_token`: dirección de `CLPToken`. `_oraculoUF`: dirección de `UFOracleMock`.
      - `_hashTerminos`: `keccak256` del texto del contrato (por ejemplo, con `ethers.id("texto")`).
      - `_rentaUFCentesimas`: `1250` (12,50 UF). `_mesesGarantia`: `1`. `_duracionMeses`: `12`.
      - `_mediadores`: tres cuentas distintas entre sí y de las partes, en formato `["0x..","0x..","0x.."]`.
4. Abrir `index.html`, elegir "Blockchain real", pegar la dirección de `ArriendoSeguro` y conectar la wallet.
5. Flujo: faucet de CLPT (arrendatario) → firmar (ambas partes) → depositar → liberar o reclamar → aceptar o rechazar → votar.

Nota: el reclamo solo puede abrirse después de la fecha de término (12 meses). Para probarlo rápido, despliegue con `_duracionMeses = 1` y espere, o use el modo demostración, que permite avanzar el tiempo.

## Seguridad

Prototipo académico, no auditado. Usar solo en redes de prueba.
