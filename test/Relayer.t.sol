// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "forge-std/Test.sol";
import "../src/Relayer.sol";
import "../src/SIPoD.sol";
import "../src/InventoryToken.sol";
import "../src/InventoryTokenFactory.sol";

/**
 * @title RelayerTest
 * @notice Тесты для мета-транзакций через Relayer + SIPoD
 *
 * @dev Проверяет:
 *      - Успешное выполнение meta-tx (acceptShipment от имени поставщика без газа)
 *      - Полный цикл поставки через meta-tx
 *      - Проверку подписи (неверная подпись → реверт)
 *      - Проверку nonce (повторный запрос → реверт)
 *      - Проверку deadline (просроченный запрос → реверт)
 *      - Запросы: nonces, getRequestHash, DOMAIN_SEPARATOR
 *
 *      Важно: EIP-712 подпись вычисляется как:
 *      digest = keccak256("\x19\x01" || DOMAIN_SEPARATOR || structHash)
 *      где structHash = getRequestHash(request)
 */
contract RelayerTest is Test {
    Relayer public relayer;
    SIPoD public sipod;
    InventoryToken public tokenImpl;
    InventoryTokenFactory public tokenFactory;

    address public factory;
    address public supplier;
    address public carrier;
    address public qc;
    address public relayerAddr;

    uint256 public supplierPrivateKey;
    uint256 public carrierPrivateKey;

    address public steelToken;
    bytes32 public shipmentId;

    function setUp() public {
        // Адреса
        factory = makeAddr("factory");
        qc = makeAddr("qc");
        relayerAddr = makeAddr("relayer");

        // Приватные ключи для подписи (тестовые)
        supplierPrivateKey = 0xA11CE;
        carrierPrivateKey = 0xB0B;

        // Создаём адреса из приватных ключей (гарантирует соответствие ключ ↔ адрес)
        supplier = vm.addr(supplierPrivateKey);
        carrier = vm.addr(carrierPrivateKey);

        // Деплой Relayer
        relayer = new Relayer("SIPoD Relayer", "1");

        // Деплой SIPoD с trusted forwarder = Relayer
        vm.startPrank(factory);
        SIPoD impl = new SIPoD();
        bytes memory initData = abi.encodeCall(SIPoD.initialize, (factory, address(relayer)));
        address proxy = address(new ERC1967Proxy(address(impl), initData));
        sipod = SIPoD(proxy);
        vm.stopPrank();

        // Деплой Factory и токена
        tokenImpl = new InventoryToken();
        tokenFactory = new InventoryTokenFactory(address(tokenImpl));

        vm.prank(factory);
        sipod.setTokenFactory(address(tokenFactory));

        vm.prank(factory);
        steelToken = sipod.createInventoryToken("Steel 09G2S", "STL", unicode"Сталь 09Г2С");

        // Регистрируем контрагентов
        vm.startPrank(factory);
        sipod.registerSupplier(unicode"ООО Поставщик", supplier);
        sipod.registerCarrier(unicode"ООО Перевозчик", carrier);
        sipod.grantRole(sipod.QC_ROLE(), qc);
        vm.stopPrank();

        // Создаём поставку
        vm.prank(factory);
        shipmentId = sipod.createShipment(supplier, steelToken, 100);
    }

    /* ========== УСПЕШНОЕ ВЫПОЛНЕНИЕ META-TX ========== */
    /**
     * @notice Поставщик подписывает acceptShipment, Relayer выполняет
     * @dev Проверяет:
     *      - Статус изменился на Accepted
     *      - Nonce увеличился
     *      - _msgSender() в SIPoD = supplier (через ERC-2771)
     */
    function test_Forward_AcceptShipment() public {
        bytes memory data = abi.encodeCall(sipod.acceptShipment, shipmentId);
        _executeMetaTx(supplier, supplierPrivateKey, address(sipod), data);

        // Статус изменился
        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Accepted)
        );

        // Nonce увеличился
        assertEq(relayer.nonces(supplier), 1);
    }

    /**
     * @notice Полный цикл поставки через meta-tx
     * @dev accept → ship → updateTransit — все через Relayer.
     *      Поставщик и перевозчик не платят газ.
     */
    function test_Forward_FullCycle() public {
        // 1. Accept через meta-tx (поставщик)
        bytes memory acceptData = abi.encodeCall(sipod.acceptShipment, shipmentId);
        _executeMetaTx(supplier, supplierPrivateKey, address(sipod), acceptData);

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Accepted)
        );

        // 2. Ship через meta-tx (поставщик)
        bytes memory shipData = abi.encodeCall(sipod.shipShipment, (shipmentId, carrier));
        _executeMetaTx(supplier, supplierPrivateKey, address(sipod), shipData);

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Shipped)
        );

        // 3. UpdateTransit через meta-tx (перевозчик)
        bytes memory transitData = abi.encodeCall(sipod.updateTransitStatus, (shipmentId, unicode"В пути"));
        _executeMetaTx(carrier, carrierPrivateKey, address(sipod), transitData);

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.InTransit)
        );

        // 4. Завод подтверждает доставку (обычная tx)
        vm.prank(factory);
        sipod.confirmDelivery(shipmentId);

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Delivered)
        );
    }

    /* ========== ОШИБКИ ПОДПИСИ ========== */
    /**
     * @notice Неверная подпись вызывает ошибку InvalidSignature
     * @dev Подписывает НЕ поставщик, а другой адрес.
     *      Relayer._verifySignature проверяет, что recovered == request.from.
     */
    function test_Revert_InvalidSignature() public {
        bytes memory data = abi.encodeCall(sipod.acceptShipment, shipmentId);

        IRelayer.ForwardRequest memory request = IRelayer.ForwardRequest({
            from: supplier,
            to: address(sipod),
            data: data,
            nonce: relayer.nonces(supplier),
            deadline: block.timestamp + 1 hours
        });

        // Подписывает кто-то другой (не supplier)
        uint256 wrongKey = 0xDEAD;
        address wrongSigner = vm.addr(wrongKey);
        bytes32 digest = _getEIP712Digest(request);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(wrongKey, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        vm.prank(relayerAddr);
        vm.expectRevert(
            abi.encodeWithSelector(IRelayer.InvalidSignature.selector, supplier, wrongSigner)
        );
        relayer.forward(request, signature);
    }

    /* ========== ОШИБКИ NONCE ========== */
    /**
     * @notice Повторное использование того же nonce вызывает ошибку
     * @dev После первого forward nonce увеличивается с 0 до 1.
     *      Повторный запрос с nonce=0 ревертится.
     */
    function test_Revert_InvalidNonce() public {
        // Первый вызов — успешный
        bytes memory data = abi.encodeCall(sipod.acceptShipment, shipmentId);
        _executeMetaTx(supplier, supplierPrivateKey, address(sipod), data);

        // Повторный вызов с тем же nonce
        IRelayer.ForwardRequest memory request = IRelayer.ForwardRequest({
            from: supplier,
            to: address(sipod),
            data: data,
            nonce: 0, // nonce уже использован
            deadline: block.timestamp + 1 hours
        });

        bytes32 digest = _getEIP712Digest(request);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(supplierPrivateKey, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        vm.prank(relayerAddr);
        vm.expectRevert(abi.encodeWithSelector(IRelayer.InvalidNonce.selector, 1, 0));
        relayer.forward(request, signature);
    }

    /* ========== ОШИБКИ DEADLINE ========== */
    /**
     * @notice Просроченный запрос вызывает ошибку RequestExpired
     * @dev deadline в прошлом → Relayer.forward ревертится
     */
    function test_Revert_RequestExpired() public {
        bytes memory data = abi.encodeCall(sipod.acceptShipment, shipmentId);

        IRelayer.ForwardRequest memory request = IRelayer.ForwardRequest({
            from: supplier,
            to: address(sipod),
            data: data,
            nonce: relayer.nonces(supplier),
            deadline: block.timestamp - 1 // уже истёк
        });

        bytes32 digest = _getEIP712Digest(request);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(supplierPrivateKey, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        vm.prank(relayerAddr);
        vm.expectRevert(
            abi.encodeWithSelector(IRelayer.RequestExpired.selector, request.deadline, block.timestamp)
        );
        relayer.forward(request, signature);
    }

    /* ========== ЗАПРОСЫ ========== */
    /**
     * @notice nonces возвращает текущий nonce пользователя
     */
    function test_Nonces() public {
        assertEq(relayer.nonces(supplier), 0);

        bytes memory data = abi.encodeCall(sipod.acceptShipment, shipmentId);
        _executeMetaTx(supplier, supplierPrivateKey, address(sipod), data);

        assertEq(relayer.nonces(supplier), 1);
    }

    /**
     * @notice getRequestHash возвращает предсказуемый хэш
     * @dev Одинаковые запросы → одинаковый хэш
     */
    function test_GetRequestHash() public view {
        bytes memory data = abi.encodeCall(sipod.acceptShipment, shipmentId);

        IRelayer.ForwardRequest memory request = IRelayer.ForwardRequest({
            from: supplier,
            to: address(sipod),
            data: data,
            nonce: 0,
            deadline: block.timestamp + 1 hours
        });

        bytes32 hash1 = relayer.getRequestHash(request);
        bytes32 hash2 = relayer.getRequestHash(request);
        assertEq(hash1, hash2);
    }

    /**
     * @notice DOMAIN_SEPARATOR не нулевой
     */
    function test_DomainSeparator() public view {
        assertTrue(relayer.DOMAIN_SEPARATOR() != bytes32(0));
    }

    /* ========== ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ ========== */
    /**
     * @notice Выполнить meta-tx: создать запрос, подписать, отправить через Relayer
     * @param _user      Адрес пользователя (кто подписывает)
     * @param _privKey   Приватный ключ пользователя
     * @param _target    Целевой контракт (SIPoD)
     * @param _data      Данные вызова (abi.encodeCall)
     * @dev Вычисляет полный EIP-712 хэш:
     *      digest = keccak256("\x19\x01" || DOMAIN_SEPARATOR || structHash)
     */
    function _executeMetaTx(
        address _user,
        uint256 _privKey,
        address _target,
        bytes memory _data
    ) private {
        IRelayer.ForwardRequest memory request = IRelayer.ForwardRequest({
            from: _user,
            to: _target,
            data: _data,
            nonce: relayer.nonces(_user),
            deadline: block.timestamp + 1 hours
        });

        bytes32 digest = _getEIP712Digest(request);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_privKey, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        vm.prank(relayerAddr);
        bool success = relayer.forward(request, signature);
        assertTrue(success);
    }

    /**
     * @notice Вычисляет полный EIP-712 хэш для подписи
     * @dev digest = keccak256("\x19\x01" || DOMAIN_SEPARATOR || structHash)
     *      Именно этот хэш ожидает Relayer._verifySignature (через _hashTypedDataV4)
     */
    function _getEIP712Digest(IRelayer.ForwardRequest memory _request) private view returns (bytes32) {
        bytes32 structHash = relayer.getRequestHash(_request);
        bytes32 domainSeparator = relayer.DOMAIN_SEPARATOR();
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
    }
}

/**
 * @title ERC1967Proxy
 * @notice Минимальный прокси для UUPS-контрактов
 */
contract ERC1967Proxy {
    address private immutable _implementation;

    constructor(address _impl, bytes memory _data) {
        _implementation = _impl;
        (bool success, ) = _impl.delegatecall(_data);
        require(success, "Proxy: init failed");
    }

    fallback() external payable {
        address impl = _implementation;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let result := delegatecall(gas(), impl, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}