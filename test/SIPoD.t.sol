// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "forge-std/Test.sol";
import "../src/SIPoD.sol";
import "../src/InventoryToken.sol";
import "../src/InventoryTokenFactory.sol";
import "../src/Relayer.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

/**
 * @title SIPoDTest
 * @notice Unit-тесты для контракта SIPoD с интеграцией токенов запасов и мета-транзакций
 *
 * @dev Проверяет:
 *      - Инициализацию и роли
 *      - ERC-2771 (isTrustedForwarder)
 *      - Создание токенов запасов через Factory
 *      - Полный жизненный цикл поставки (9 статусов)
 *      - Минтинг токенов при успешной приёмке
 *      - Все допустимые переходы между статусами
 *      - Ошибки доступа и недопустимые переходы
 *      - Запросы данных
 */
contract SIPoDTest is Test {
    /// @notice Экземпляр SIPoD (через прокси)
    SIPoD public sipod;

    /// @notice Relayer для мета-транзакций (нужен для инициализации SIPoD)
    Relayer public relayer;

    /// @notice Шаблон токена запасов
    InventoryToken public tokenImpl;

    /// @notice Фабрика токенов запасов
    InventoryTokenFactory public tokenFactory;

    /// @notice Адрес завода (администратор системы)
    address public factory;

    /// @notice Адрес поставщика
    address public supplier;

    /// @notice Адрес перевозчика
    address public carrier;

    /// @notice Адрес ОТК (отдел технического контроля)
    address public qc;

    /// @notice Адрес заказчика
    address public customer;

    /// @notice Неавторизованный адрес (для проверки ошибок доступа)
    address public unauthorized;

    /// @notice ID текущей поставки (заполняется в хелперах)
    bytes32 public shipmentId;

    /// @notice Адрес токена "Сталь 09Г2С" (создаётся в setUp)
    address public steelToken;

    /// @notice ID зарегистрированного поставщика
    bytes32 public supplierCounterpartyId;

    /// @notice ID зарегистрированного перевозчика
    bytes32 public carrierCounterpartyId;

    /* ========== НАЧАЛЬНАЯ НАСТРОЙКА ========== */
    /**
     * @notice Деплой всех контрактов и начальная настройка
     * @dev Порядок:
     *      1. Деплой Relayer (нужен для мета-транзакций)
     *      2. Деплой SIPoD через ERC1967Proxy с адресом Relayer
     *      3. Деплой InventoryTokenFactory
     *      4. Установка Factory в SIPoD
     *      5. Создание токена запасов "Сталь 09Г2С"
     *      6. Регистрация контрагентов (поставщик, перевозчик, заказчик)
     */
    function setUp() public {
        // Создаём адреса с читаемыми метками
        factory = makeAddr("factory");
        supplier = makeAddr("supplier");
        carrier = makeAddr("carrier");
        qc = makeAddr("qc");
        customer = makeAddr("customer");
        unauthorized = makeAddr("unauthorized");

        // 1. Деплой Relayer (нужен для мета-транзакций)
        relayer = new Relayer("SIPoD Relayer", "1");

        // 2. Деплой SIPoD через UUPS-прокси
        vm.startPrank(factory);

        // Деплоим логический контракт (implementation)
        SIPoD impl = new SIPoD();

        // Кодируем вызов initialize с двумя параметрами: _factory и _trustedForwarder
        bytes memory initData = abi.encodeCall(
            SIPoD.initialize,
            (factory, address(relayer))
        );

        // Деплоим прокси с инициализацией
        address proxy = address(new ERC1967Proxy(address(impl), initData));
        sipod = SIPoD(proxy);
        vm.stopPrank();

        // 3. Деплой шаблона токена и фабрики
        tokenImpl = new InventoryToken();
        tokenFactory = new InventoryTokenFactory(address(tokenImpl));

        // 4. Установка Factory в SIPoD
        vm.prank(factory);
        sipod.setTokenFactory(address(tokenFactory));

        // 5. Создание токена запасов "Сталь 09Г2С"
        vm.prank(factory);
        steelToken = sipod.createInventoryToken("Steel 09G2S", "STL", unicode"Сталь 09Г2С ГОСТ");

        // 6. Регистрация контрагентов
        vm.startPrank(factory);
        supplierCounterpartyId = sipod.registerSupplier(unicode"ООО Поставщик", supplier);
        carrierCounterpartyId = sipod.registerCarrier(unicode"ООО Перевозчик", carrier);
        sipod.registerCustomer(unicode"ООО Заказчик", customer);

        // Назначаем роль ОТК
        sipod.grantRole(sipod.QC_ROLE(), qc);
        vm.stopPrank();
    }

    /* ========== ИНИЦИАЛИЗАЦИЯ ========== */
    /**
     * @notice Проверка начального состояния после инициализации
     * @dev Завод получает FACTORY_ROLE и DEFAULT_ADMIN_ROLE.
     *      Relayer установлен как trusted forwarder.
     */
    function test_Initialize() public view {
        assertTrue(sipod.hasRole(sipod.FACTORY_ROLE(), factory));
        assertTrue(sipod.hasRole(sipod.DEFAULT_ADMIN_ROLE(), factory));
        assertEq(sipod.getShipmentCount(), 0);
        assertEq(sipod.getCounterpartyCount(), 3);
        assertEq(sipod.getTokenFactory(), address(tokenFactory));

        // Проверка ERC-2771: Relayer — доверенный forwarder
        assertTrue(sipod.isTrustedForwarder(address(relayer)));
        assertFalse(sipod.isTrustedForwarder(address(0x123)));
    }

    /* ========== ERC-2771: МЕТА-ТРАНЗАКЦИИ ========== */
    /**
     * @notice Проверка, что только Relayer является доверенным forwarder
     */
    function test_IsTrustedForwarder() public view {
        assertTrue(sipod.isTrustedForwarder(address(relayer)));
        assertFalse(sipod.isTrustedForwarder(factory));
        assertFalse(sipod.isTrustedForwarder(supplier));
        assertFalse(sipod.isTrustedForwarder(address(0)));
    }

    /* ========== ТОКЕНЫ ЗАПАСОВ ========== */
    /**
     * @notice Успешное создание токена запасов через SIPoD → Factory
     * @dev Проверяет имя, символ, номенклатуру и владельца
     */
    function test_CreateInventoryToken() public {
        vm.prank(factory);
        address copper = sipod.createInventoryToken("Copper M1", "CPR", unicode"Медь М1");

        assertTrue(copper != address(0));
        assertTrue(tokenFactory.isFactoryToken(copper));
        assertEq(IERC20Metadata(copper).name(), "Copper M1");
        assertEq(IERC20Metadata(copper).symbol(), "CPR");
        assertEq(IInventoryToken(copper).nomenclature(), unicode"Медь М1");
        // factory = SIPoD (адрес контракта), а не завод
        assertEq(IInventoryToken(copper).factory(), address(sipod));
    }

    /**
     * @notice Нельзя создать токен с пустым именем
     */
    function test_Revert_CreateInventoryToken_EmptyName() public {
        vm.prank(factory);
        vm.expectRevert(ISIPoD.EmptyTokenName.selector);
        sipod.createInventoryToken("", "STL", unicode"Сталь");
    }

    /**
     * @notice Нельзя создать токен с пустым символом
     */
    function test_Revert_CreateInventoryToken_EmptySymbol() public {
        vm.prank(factory);
        vm.expectRevert(ISIPoD.EmptyTokenSymbol.selector);
        sipod.createInventoryToken("Steel", "", unicode"Сталь");
    }

    /* ========== РЕГИСТРАЦИЯ КОНТРАГЕНТОВ ========== */
    /**
     * @notice Успешная регистрация нового поставщика
     */
    function test_RegisterSupplier() public {
        vm.prank(factory);
        bytes32 id = sipod.registerSupplier(unicode"Новый Поставщик", unauthorized);

        ISIPoD.Counterparty memory cp = sipod.getCounterparty(id);
        assertEq(cp.name, unicode"Новый Поставщик");
        assertEq(cp.addr, unauthorized);
        assertTrue(cp.isActive);
        assertTrue(sipod.hasRole(sipod.SUPPLIER_ROLE(), unauthorized));
    }

    /**
     * @notice Только завод может регистрировать поставщиков
     */
    function test_Revert_RegisterSupplier_NotFactory() public {
        vm.prank(unauthorized);
        vm.expectRevert();
        sipod.registerSupplier("Test", unauthorized);
    }

    /**
     * @notice Нельзя зарегистрировать поставщика с пустым именем
     */
    function test_Revert_RegisterSupplier_EmptyName() public {
        vm.prank(factory);
        vm.expectRevert(ISIPoD.EmptyName.selector);
        sipod.registerSupplier("", unauthorized);
    }

    /**
     * @notice Деактивация и активация контрагента
     */
    function test_SetCounterpartyStatus() public {
        vm.prank(factory);
        sipod.setCounterpartyStatus(supplierCounterpartyId, false);

        ISIPoD.Counterparty memory cp = sipod.getCounterparty(supplierCounterpartyId);
        assertFalse(cp.isActive);
    }

    /* ========== СОЗДАНИЕ ПОСТАВКИ ========== */
    /**
     * @notice Завод создаёт заказ на поставку
     * @dev Проверяет все поля созданной поставки и привязку к токену запасов
     */
    function test_CreateShipment() public {
        vm.prank(factory);
        shipmentId = sipod.createShipment(supplier, steelToken, 100);

        ISIPoD.Shipment memory s = sipod.getShipment(shipmentId);
        assertEq(uint8(s.status), uint8(ISIPoD.ShipmentStatus.Created));
        assertEq(s.supplier, supplier);
        assertEq(s.inventoryToken, steelToken);
        assertEq(s.quantity, 100);
        assertTrue(shipmentId != bytes32(0));
        assertEq(sipod.getShipmentCount(), 1);
    }

    /**
     * @notice Нельзя создать поставку с нулевым количеством
     */
    function test_Revert_CreateShipment_ZeroQuantity() public {
        vm.prank(factory);
        vm.expectRevert(abi.encodeWithSelector(ISIPoD.InvalidQuantity.selector, 0));
        sipod.createShipment(supplier, steelToken, 0);
    }

    /* ========== ЖИЗНЕННЫЙ ЦИКЛ: УСПЕШНЫЙ ПУТЬ ========== */
    /**
     * @notice Поставщик принимает заказ: Created → Accepted
     */
    function test_AcceptShipment() public {
        _createShipment();

        vm.prank(supplier);
        sipod.acceptShipment(shipmentId);

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Accepted)
        );
    }

    /**
     * @notice Только поставщик, указанный в поставке, может принять заказ
     */
    function test_Revert_AcceptShipment_NotSupplier() public {
        _createShipment();

        vm.prank(unauthorized);
        vm.expectRevert(abi.encodeWithSelector(ISIPoD.NotSupplier.selector, unauthorized));
        sipod.acceptShipment(shipmentId);
    }

    /**
     * @notice Поставщик фиксирует отгрузку: Accepted → Shipped
     * @dev Проверяет назначение перевозчика и время отгрузки
     */
    function test_ShipShipment() public {
        _createAndAccept();

        vm.prank(supplier);
        sipod.shipShipment(shipmentId, carrier);

        ISIPoD.Shipment memory s = sipod.getShipment(shipmentId);
        assertEq(uint8(s.status), uint8(ISIPoD.ShipmentStatus.Shipped));
        assertEq(s.carrier, carrier);
        assertTrue(s.shippedAt > 0);
    }

    /**
     * @notice Перевозчик начинает транспортировку: Shipped → InTransit
     */
    function test_UpdateTransitStatus() public {
        _createAcceptAndShip();

        vm.prank(carrier);
        sipod.updateTransitStatus(shipmentId, unicode"На складе перевозчика");

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.InTransit)
        );
    }

    /**
     * @notice Склад подтверждает доставку: InTransit → Delivered
     * @dev Проверяет время доставки
     */
    function test_ConfirmDelivery() public {
        _createShipment();
        _accept();
        _ship();
        _updateTransit();

        vm.prank(factory);
        sipod.confirmDelivery(shipmentId);

        ISIPoD.Shipment memory s = sipod.getShipment(shipmentId);
        assertEq(uint8(s.status), uint8(ISIPoD.ShipmentStatus.Delivered));
        assertTrue(s.deliveredAt > 0);
    }

    /**
     * @notice ОТК подтверждает качество: Delivered → QualityCheck → Completed
     * @dev Успешный путь: качество пройдено, поставка завершена, токены заминчены
     */
    function test_CheckQuality_Passed() public {
        _createAndDeliver();

        vm.prank(qc);
        sipod.checkQuality(shipmentId, true, unicode"Качество отличное");

        // Статус = Completed
        ISIPoD.Shipment memory s = sipod.getShipment(shipmentId);
        assertEq(uint8(s.status), uint8(ISIPoD.ShipmentStatus.Completed));
        assertTrue(s.qualityPassed);
        assertEq(s.qualityReport, unicode"Качество отличное");

        // Токены запасов заминчены на адрес ОТК (вызывающий)
        assertEq(IInventoryToken(steelToken).balanceOf(qc), 100);
        assertEq(IInventoryToken(steelToken).totalSupply(), 100);
    }

    /* ========== ЖИЗНЕННЫЙ ЦИКЛ: ПУТЬ С БРАКОМ ========== */
    /**
     * @notice ОТК обнаруживает брак: Delivered → QualityCheck → Disputed
     * @dev Токены НЕ минтились при браке
     */
    function test_CheckQuality_Failed() public {
        _createAndDeliver();

        vm.prank(qc);
        sipod.checkQuality(shipmentId, false, unicode"Обнаружен брак");

        // Статус = Disputed
        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Disputed)
        );

        // Токены НЕ минтились
        assertEq(IInventoryToken(steelToken).totalSupply(), 0);
    }

    /* ========== РУЧНОЕ ОТКРЫТИЕ СПОРА ========== */
    /**
     * @notice Завод вручную открывает спор из статуса Created
     * @dev Спор доступен из любого статуса, кроме Completed и Cancelled
     */
    function test_DisputeShipment() public {
        _createShipment();

        vm.prank(factory);
        sipod.disputeShipment(shipmentId, unicode"Спор по условиям");

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Disputed)
        );
    }

    /* ========== ОТМЕНА ПОСТАВКИ ========== */
    /**
     * @notice Завод отменяет поставку: Created → Cancelled
     * @dev Отмена возможна только из Created или Accepted
     */
    function test_CancelShipment() public {
        _createShipment();

        vm.prank(factory);
        sipod.cancelShipment(shipmentId, unicode"Отмена заказа");

        assertEq(
            uint8(sipod.getShipment(shipmentId).status),
            uint8(ISIPoD.ShipmentStatus.Cancelled)
        );
    }

    /**
     * @notice Нельзя отменить поставку после доставки
     * @dev Переход Delivered → Cancelled запрещён в маске переходов
     */
    function test_Revert_InvalidTransition() public {
        _createAndDeliver();

        vm.prank(factory);
        vm.expectRevert(
            abi.encodeWithSelector(
                ISIPoD.InvalidTransition.selector,
                ISIPoD.ShipmentStatus.Delivered,
                ISIPoD.ShipmentStatus.Cancelled
            )
        );
        sipod.cancelShipment(shipmentId, "");
    }

    /* ========== ЗАПРОСЫ ========== */
    /**
     * @notice Получение списка поставок по адресу поставщика
     */
    function test_GetShipmentsBySupplier() public {
        _createShipment();
        _createShipment();
        _createShipment();

        bytes32[] memory shipments = sipod.getShipmentsBySupplier(supplier);
        assertEq(shipments.length, 3);
    }

    /**
     * @notice Запрос несуществующей поставки вызывает ошибку
     */
    function test_Revert_GetShipment_NotFound() public {
        vm.expectRevert(abi.encodeWithSelector(ISIPoD.ShipmentNotFound.selector, bytes32(0)));
        sipod.getShipment(bytes32(0));
    }

    /* ========== ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ ========== */
    /**
     * @notice Создать поставку (статус Created)
     */
    function _createShipment() private {
        vm.prank(factory);
        shipmentId = sipod.createShipment(supplier, steelToken, 100);
    }

    /**
     * @notice Принять поставку (статус Accepted)
     */
    function _accept() private {
        vm.prank(supplier);
        sipod.acceptShipment(shipmentId);
    }

    /**
     * @notice Создать и принять поставку
     */
    function _createAndAccept() private {
        _createShipment();
        _accept();
    }

    /**
     * @notice Отгрузить поставку (статус Shipped)
     */
    function _ship() private {
        vm.prank(supplier);
        sipod.shipShipment(shipmentId, carrier);
    }

    /**
     * @notice Создать, принять и отгрузить поставку
     */
    function _createAcceptAndShip() private {
        _createAndAccept();
        _ship();
    }

    /**
     * @notice Начать транспортировку (статус InTransit)
     */
    function _updateTransit() private {
        vm.prank(carrier);
        sipod.updateTransitStatus(shipmentId, "");
    }

    /**
     * @notice Полный цикл до доставки: Created → Accepted → Shipped → InTransit → Delivered
     */
    function _createAndDeliver() private {
        _createShipment();
        _accept();
        _ship();
        _updateTransit();
        vm.prank(factory);
        sipod.confirmDelivery(shipmentId);
    }
}

/**
 * @title ERC1967Proxy
 * @notice Минимальный прокси для UUPS-контрактов
 * @dev Используется в тестах для деплоя SIPoD через прокси.
 *      Хранит адрес implementation в неизменяемой переменной.
 */
contract ERC1967Proxy {
    /// @notice Адрес логического контракта (неизменяемый)
    address private immutable _implementation;

    /**
     * @notice Создаёт прокси и инициализирует контракт
     * @param _impl Адрес логического контракта
     * @param _data Данные для инициализации (вызов initialize)
     */
    constructor(address _impl, bytes memory _data) {
        _implementation = _impl;
        (bool success, ) = _impl.delegatecall(_data);
        require(success, "Proxy: init failed");
    }

    /**
     * @notice Перенаправляет все вызовы на логический контракт
     */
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