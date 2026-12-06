// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/*
 * ArriendoSeguro - EFT BCY0010 Fundamentos de Blockchain
 * Autor: Isam Mejias | Docente: Gonzalo Garcia
 *
 * Contiene tres contratos para desplegar en una red de pruebas (p. ej. Sepolia) o en Remix:
 *   1) CLPToken       -> token ERC-20 de prueba (1 token = 1 peso chileno, 0 decimales).
 *   2) UFOracleMock   -> oraculo compatible con la interfaz de Chainlink (valor de la UF en CLP).
 *   3) ArriendoSeguro -> contrato principal: garantia de arriendo en custodia (escrow).
 *
 * Solo para fines academicos. No ha sido auditado. No usar con fondos reales.
 */

/* ------------------------------------------------------------------ */
/* Interfaces minimas                                                  */
/* ------------------------------------------------------------------ */

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

// Misma firma que AggregatorV3Interface de Chainlink.
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

/* ------------------------------------------------------------------ */
/* 1) Token de prueba                                                  */
/* ------------------------------------------------------------------ */

contract CLPToken is IERC20 {
    string public constant name = "Peso Chileno Digital (prueba)";
    string public constant symbol = "CLPT";
    uint8 public constant decimals = 0;

    uint256 public totalSupply;
    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    // Grifo de pruebas: cualquiera puede acuñar hasta 5.000.000 CLPT por llamada.
    function faucet(uint256 monto) external {
        require(monto > 0 && monto <= 5_000_000, "monto fuera de rango");
        totalSupply += monto;
        balanceOf[msg.sender] += monto;
        emit Transfer(address(0), msg.sender, monto);
    }

    function approve(address spender, uint256 monto) external returns (bool) {
        allowance[msg.sender][spender] = monto;
        emit Approval(msg.sender, spender, monto);
        return true;
    }

    function transfer(address to, uint256 monto) external override returns (bool) {
        _mover(msg.sender, to, monto);
        return true;
    }

    function transferFrom(address from, address to, uint256 monto) external override returns (bool) {
        uint256 permitido = allowance[from][msg.sender];
        require(permitido >= monto, "allowance insuficiente");
        if (permitido != type(uint256).max) {
            allowance[from][msg.sender] = permitido - monto;
        }
        _mover(from, to, monto);
        return true;
    }

    function _mover(address from, address to, uint256 monto) internal {
        require(to != address(0), "destino invalido");
        require(balanceOf[from] >= monto, "saldo insuficiente");
        balanceOf[from] -= monto;
        balanceOf[to] += monto;
        emit Transfer(from, to, monto);
    }
}

/* ------------------------------------------------------------------ */
/* 2) Oraculo de la UF (simulado)                                      */
/* ------------------------------------------------------------------ */

/*
 * En produccion, el valor de la UF lo publicaria un oraculo descentralizado que lea la
 * fuente oficial (Banco Central de Chile / CMF). Aqui el dueño actualiza el valor a mano
 * para poder probar el flujo. El contrato principal solo conoce la interfaz, por lo que
 * cambiar de oraculo no exige modificar su logica.
 */
contract UFOracleMock is AggregatorV3Interface {
    address public immutable owner;
    int256 private _valor; // CLP con 2 decimales (ej. 39500.00 -> 3950000)
    uint256 private _actualizado;
    uint80 private _ronda;

    event ValorActualizado(int256 valor, uint256 fecha);

    constructor(int256 valorInicial) {
        require(valorInicial > 0, "valor invalido");
        owner = msg.sender;
        _set(valorInicial);
    }

    function setValor(int256 nuevoValor) external {
        require(msg.sender == owner, "solo owner");
        require(nuevoValor > 0, "valor invalido");
        _set(nuevoValor);
    }

    function decimals() external pure override returns (uint8) {
        return 2;
    }

    function latestRoundData()
        external
        view
        override
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (_ronda, _valor, _actualizado, _actualizado, _ronda);
    }

    function _set(int256 v) internal {
        _valor = v;
        _actualizado = block.timestamp;
        _ronda += 1;
        emit ValorActualizado(v, block.timestamp);
    }
}

/* ------------------------------------------------------------------ */
/* 3) Contrato principal                                               */
/* ------------------------------------------------------------------ */

contract ArriendoSeguro {
    /* ---------- Estado (datos actuales) ---------- */

    enum Estado {
        Creado, // contrato desplegado, faltan firmas
        Firmado, // ambas partes firmaron, falta la garantia
        Activo, // garantia en custodia, arriendo en curso
        EnDisputa, // el arrendador reclamo un descuento
        Finalizado // garantia liquidada
    }

    // Participantes
    address public immutable arrendador;
    address public immutable arrendatario;
    address[3] public mediadores; // DAO simplificada: decide 2 de 3

    // Terminos y condiciones (logica del acuerdo)
    IERC20 public immutable token;
    AggregatorV3Interface public immutable oraculoUF;
    bytes32 public immutable hashTerminos; // keccak256 del texto del contrato de arriendo
    uint32 public immutable rentaUFCentesimas; // 12,50 UF -> 1250
    uint8 public immutable mesesGarantia;
    uint8 public immutable duracionMeses;

    uint256 public constant MAX_EDAD_ORACULO = 1 days;
    uint256 public constant PLAZO_RECLAMO = 30 days;

    // Datos variables
    Estado public estado;
    bool public firmoArrendador;
    bool public firmoArrendatario;
    uint256 public garantiaMonto; // en unidades del token (CLPT)
    uint256 public fechaTermino;
    uint256 public montoReclamado;
    bytes32 public hashMotivo;
    bool public reclamoRechazado;
    uint8 public votosArrendador;
    uint8 public votosArrendatario;
    mapping(address => bool) public yaVoto;

    /* ---------- Eventos (trazabilidad) ---------- */

    event Firmado(address indexed parte, uint256 fecha);
    event GarantiaDepositada(uint256 monto, uint256 valorUFCentesimas, uint256 fechaTermino);
    event ReclamoAbierto(uint256 monto, bytes32 hashMotivo);
    event ReclamoRechazado();
    event VotoEmitido(address indexed mediador, bool aFavorArrendador);
    event GarantiaLiquidada(uint256 aArrendador, uint256 aArrendatario, string via);

    /* ---------- Errores ---------- */

    error NoAutorizado();
    error EstadoInvalido();
    error FirmaInvalida();
    error OraculoInvalido();
    error MontoInvalido();
    error FueraDePlazo();
    error TransferenciaFallida();

    /* ---------- Modificadores ---------- */

    modifier soloArrendador() {
        if (msg.sender != arrendador) revert NoAutorizado();
        _;
    }

    modifier soloArrendatario() {
        if (msg.sender != arrendatario) revert NoAutorizado();
        _;
    }

    modifier soloMediador() {
        if (!esMediador(msg.sender)) revert NoAutorizado();
        _;
    }

    modifier en(Estado requerido) {
        if (estado != requerido) revert EstadoInvalido();
        _;
    }

    /* ---------- Construccion ---------- */

    constructor(
        address _arrendador,
        address _arrendatario,
        address _token,
        address _oraculoUF,
        bytes32 _hashTerminos,
        uint32 _rentaUFCentesimas,
        uint8 _mesesGarantia,
        uint8 _duracionMeses,
        address[3] memory _mediadores
    ) {
        require(_arrendador != address(0) && _arrendatario != address(0), "partes invalidas");
        require(_arrendador != _arrendatario, "las partes deben ser distintas");
        require(_token != address(0) && _oraculoUF != address(0), "token u oraculo invalido");
        require(_rentaUFCentesimas > 0, "renta invalida");
        require(_mesesGarantia > 0 && _mesesGarantia <= 3, "garantia entre 1 y 3 meses");
        require(_duracionMeses > 0, "duracion invalida");

        for (uint256 i = 0; i < 3; i++) {
            address m = _mediadores[i];
            require(m != address(0) && m != _arrendador && m != _arrendatario, "mediador invalido");
            for (uint256 j = 0; j < i; j++) {
                require(_mediadores[j] != m, "mediadores repetidos");
            }
            mediadores[i] = m;
        }

        arrendador = _arrendador;
        arrendatario = _arrendatario;
        token = IERC20(_token);
        oraculoUF = AggregatorV3Interface(_oraculoUF);
        hashTerminos = _hashTerminos;
        rentaUFCentesimas = _rentaUFCentesimas;
        mesesGarantia = _mesesGarantia;
        duracionMeses = _duracionMeses;
        estado = Estado.Creado;
    }

    /* ---------- Firma digital para iniciar ---------- */

    // Resumen de 32 bytes que cada parte firma con su llave privada (personal_sign).
    function hashAFirmar() public view returns (bytes32) {
        return keccak256(abi.encodePacked(address(this), block.chainid, hashTerminos));
    }

    // Recibe la firma ECDSA (65 bytes) de una de las partes. Puede enviarla cualquiera:
    // lo que se verifica es quien firmo, no quien paga el gas.
    function firmar(bytes calldata firma) external en(Estado.Creado) {
        bytes32 digest = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", hashAFirmar())
        );
        address firmante = _recuperar(digest, firma);

        if (firmante == arrendador && !firmoArrendador) {
            firmoArrendador = true;
        } else if (firmante == arrendatario && !firmoArrendatario) {
            firmoArrendatario = true;
        } else {
            revert FirmaInvalida();
        }

        emit Firmado(firmante, block.timestamp);

        if (firmoArrendador && firmoArrendatario) {
            estado = Estado.Firmado;
        }
    }

    /* ---------- Oraculo y calculo de la garantia ---------- */

    // Valor de la UF en CLP con 2 decimales, validando frescura y signo.
    function valorUFCentesimas() public view returns (uint256) {
        (, int256 respuesta, , uint256 actualizado, ) = oraculoUF.latestRoundData();
        if (
            respuesta <= 0 ||
            actualizado == 0 ||
            actualizado > block.timestamp ||
            block.timestamp - actualizado > MAX_EDAD_ORACULO
        ) revert OraculoInvalido();

        uint8 d = oraculoUF.decimals();
        if (d > 2) return uint256(respuesta) / (10 ** (d - 2));
        return uint256(respuesta) * (10 ** (2 - d));
    }

    // garantia (CLP) = renta (UF) x meses x valor UF (CLP)
    function calcularGarantia() public view returns (uint256) {
        return (uint256(rentaUFCentesimas) * mesesGarantia * valorUFCentesimas()) / 10_000;
    }

    /* ---------- Operaciones ---------- */

    // El arrendatario aprueba antes el monto al contrato (token.approve) y luego deposita.
    function depositarGarantia() external soloArrendatario en(Estado.Firmado) {
        uint256 uf = valorUFCentesimas();
        uint256 monto = (uint256(rentaUFCentesimas) * mesesGarantia * uf) / 10_000;
        if (monto == 0) revert MontoInvalido();

        garantiaMonto = monto;
        fechaTermino = block.timestamp + uint256(duracionMeses) * 30 days;
        estado = Estado.Activo;
        emit GarantiaDepositada(monto, uf, fechaTermino);

        if (!token.transferFrom(msg.sender, address(this), monto)) revert TransferenciaFallida();
    }

    // El arrendador devuelve la garantia completa (sin reclamos).
    function liberarGarantia() external soloArrendador en(Estado.Activo) {
        _liquidar(0, garantiaMonto, "liberacion del arrendador");
    }

    // El arrendador reclama un descuento una vez terminado el plazo y dentro de la ventana.
    function abrirReclamo(uint256 monto, bytes32 motivo) external soloArrendador en(Estado.Activo) {
        if (block.timestamp < fechaTermino || block.timestamp > fechaTermino + PLAZO_RECLAMO) {
            revert FueraDePlazo();
        }
        if (monto == 0 || monto > garantiaMonto) revert MontoInvalido();

        montoReclamado = monto;
        hashMotivo = motivo; // hash de la evidencia (fotos, informe), guardada fuera de la cadena
        estado = Estado.EnDisputa;
        emit ReclamoAbierto(monto, motivo);
    }

    // El arrendatario acepta el reclamo: se paga al arrendador y se devuelve el resto.
    function aceptarReclamo() external soloArrendatario en(Estado.EnDisputa) {
        _liquidar(montoReclamado, garantiaMonto - montoReclamado, "reclamo aceptado");
    }

    // El arrendatario rechaza el reclamo: decide el panel de mediadores.
    function rechazarReclamo() external soloArrendatario en(Estado.EnDisputa) {
        require(!reclamoRechazado, "ya rechazado");
        reclamoRechazado = true;
        emit ReclamoRechazado();
    }

    // Votacion 2 de 3. La segunda coincidencia cierra la disputa.
    function votar(bool aFavorArrendador) external soloMediador en(Estado.EnDisputa) {
        require(reclamoRechazado, "el reclamo no fue rechazado");
        require(!yaVoto[msg.sender], "ya voto");
        yaVoto[msg.sender] = true;

        if (aFavorArrendador) {
            votosArrendador += 1;
        } else {
            votosArrendatario += 1;
        }
        emit VotoEmitido(msg.sender, aFavorArrendador);

        if (votosArrendador >= 2) {
            _liquidar(montoReclamado, garantiaMonto - montoReclamado, "mediadores a favor del arrendador");
        } else if (votosArrendatario >= 2) {
            _liquidar(0, garantiaMonto, "mediadores a favor del arrendatario");
        }
    }

    // Si el arrendador no reclama a tiempo, el arrendatario recupera todo por inactividad.
    function retirarPorInactividad() external soloArrendatario en(Estado.Activo) {
        if (block.timestamp <= fechaTermino + PLAZO_RECLAMO) revert FueraDePlazo();
        _liquidar(0, garantiaMonto, "vencio el plazo de reclamo");
    }

    /* ---------- Consultas ---------- */

    function esMediador(address cuenta) public view returns (bool) {
        return cuenta == mediadores[0] || cuenta == mediadores[1] || cuenta == mediadores[2];
    }

    function saldoCustodia() external view returns (uint256) {
        return token.balanceOf(address(this));
    }

    /* ---------- Internas ---------- */

    // Patron checks-effects-interactions: cambia el estado antes de mover fondos.
    function _liquidar(uint256 aArrendador, uint256 aArrendatario, string memory via) internal {
        estado = Estado.Finalizado;
        emit GarantiaLiquidada(aArrendador, aArrendatario, via);
        if (aArrendador > 0 && !token.transfer(arrendador, aArrendador)) revert TransferenciaFallida();
        if (aArrendatario > 0 && !token.transfer(arrendatario, aArrendatario)) revert TransferenciaFallida();
    }

    function _recuperar(bytes32 digest, bytes calldata firma) internal pure returns (address) {
        if (firma.length != 65) revert FirmaInvalida();
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(firma.offset)
            s := calldataload(add(firma.offset, 32))
            v := byte(0, calldataload(add(firma.offset, 64)))
        }
        if (v < 27) v += 27;
        if (v != 27 && v != 28) revert FirmaInvalida();
        // Rechaza firmas maleables (s en la mitad superior de la curva).
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            revert FirmaInvalida();
        }
        address firmante = ecrecover(digest, v, r, s);
        if (firmante == address(0)) revert FirmaInvalida();
        return firmante;
    }
}