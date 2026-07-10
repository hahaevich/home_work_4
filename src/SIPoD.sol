// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "./ISIPoD.sol";
import "./IInventoryToken.sol";
import "./IInventoryTokenFactory.sol";

/**
 * @title SIPoD — Smart Inventory & Proof-of-Delivery
 * @notice Децентрализованная система управления запасами и поставками
 *
 * @dev Ролевая модель на основе AccessControlUpgradeable.
 *      Обновляемый через UUPS-прокси (только завод).
 *      Поддержка мета-транзакций через ручную реализацию ERC-2771.
 *
 *      Оптимизации газа:
 *      1. Битовые маски для проверки переходов статусов (один SLOAD + AND вместо двойного маппинга)
 *      2. Упаковка полей в структурах (uint64 для timestamp, uint8 для статуса)
 *      3. calldata вместо memory для строк
 *      4. unchecked для безопасных инкрементов счётчиков
 *      5. Приватная функция _registerCounterparty для устранения дублирования кода
 *
 *      Мета-транзакции (ERC-2771, ручная реализация):
 *      - _trustedForwarder — адрес Relayer
 *      - isTrustedForwarder — проверяет, что вызывающий — доверенный forwarder
 *      - _msgSender() — возвращает оригинального отправителя:
 *        если вызывающий — forwarder, извлекает адрес из последних 20 байт calldata
 *      - _msgData() — возвращает оригинальные данные:
 *        если вызывающий — forwarder, обрезает последние 20 байт
 *      - Поставщики и перевозчики подписывают вызовы, Relayer платит газ
 *
 *      Интеграция с токенами запасов:
 *      - _tokenFactory — адрес InventoryTokenFactory
 *      - createInventoryToken — создаёт токен через Factory
 *      - При успешном качестве (Completed) минтит токены получателю
 */
contract SIPoD is ISIPoD, Initializable, AccessControlUpgradeable, UUPSUpgradeable {
    /* ========== КОНСТАНТЫ РОЛЕЙ ========== */
    /// @notice Завод — администратор системы, создаёт поставки, регистрирует контрагентов
    bytes32 public constant FACTORY_ROLE = keccak256("FACTORY_ROLE");

    /// @notice Поставщик — принимает заказы, фиксирует отгрузку
    bytes32 public constant SUPPLIER_ROLE = keccak256("SUPPLIER_ROLE");

    /// @notice Перевозчик — обновляет статус транспортировки
    bytes32 public constant CARRIER_ROLE = keccak256("CARRIER_ROLE");

    /// @notice ОТК — проверяет качество поставки
    bytes32 public constant QC_ROLE = keccak256("QC_ROLE");

    /// @notice Заказчик — получатель готовой продукции (зарезервировано)
    bytes32 public constant CUSTOMER_ROLE = keccak256("CUSTOMER_ROLE");

    /// @notice Relayer — отправляет мета-транзакции
    bytes32 public constant RELAYER_ROLE = keccak256("RELAYER_ROLE");

    /* ========== ХРАНИЛИЩЕ ========== */
    /// @notice Адрес доверенного forwarder для мета-транзакций (Relayer)
    address private _trustedForwarder;

    /// @notice Адрес фабрики токенов запасов
    address private _tokenFactory;

    /// @notice Битовые маски разрешённых переходов статусов
    mapping(uint8 => uint16) private _transitionMask;

    /// @notice Поставки: shipmentId → Shipment
    mapping(bytes32 => Shipment) private _shipments;

    /// @notice Контрагенты: counterpartyId → Counterparty
    mapping(bytes32 => Counterparty) private _counterparties;

    /// @notice Список ID поставок для поставщика
    mapping(address => bytes32[]) private _supplierShipments;

    /// @notice Счётчик поставок (используется для генерации уникального ID)
    uint256 private _shipmentCounter;

    /// @notice Счётчик контрагентов (используется для генерации уникального ID)
    uint256 private _counterpartyCounter;

    /* ========== КОНСТРУКТОР И ИНИЦИАЛИЗАЦИЯ ========== */
    /**
     * @notice Блокирует инициализацию логического контракта
     * @dev Защита от атак через незаинициализированный контракт-шаблон
     */
    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Первичная инициализация контракта (вызывается один раз при создании прокси)
     * @param _factory               Адрес завода — получает FACTORY_ROLE и DEFAULT_ADMIN_ROLE
     * @param _trustedForwarderAddr  Адрес Relayer для мета-транзакций
     */
    function initialize(address _factory, address _trustedForwarderAddr) public initializer {
        __AccessControl_init();
        _trustedForwarder = _trustedForwarderAddr;

        // Завод — главный администратор системы
        _grantRole(DEFAULT_ADMIN_ROLE, _factory);
        _grantRole(FACTORY_ROLE, _factory);

        // FACTORY_ROLE управляет назначением всех остальных ролей
        _setRoleAdmin(SUPPLIER_ROLE, FACTORY_ROLE);
        _setRoleAdmin(CARRIER_ROLE, FACTORY_ROLE);
        _setRoleAdmin(QC_ROLE, FACTORY_ROLE);
        _setRoleAdmin(CUSTOMER_ROLE, FACTORY_ROLE);
        _setRoleAdmin(RELAYER_ROLE, FACTORY_ROLE);

        // Установка правил перехода между статусами поставки
        _initTransitionMasks();
    }

    /**
     * @notice Авторизация обновления контракта (UUPS)
     * @dev Только завод может обновить логику контракта
     */
    function _authorizeUpgrade(address) internal override onlyRole(FACTORY_ROLE) {}

    /* ========== ERC-2771: МЕТА-ТРАНЗАКЦИИ (ручная реализация) ========== */
    /**
     * @notice Проверяет, является ли адрес доверенным forwarder
     * @param forwarder Адрес для проверки
     * @return true если адрес совпадает с _trustedForwarder
     * @dev Используется в _msgSender() и _msgData() для определения,
     *      нужно ли извлекать оригинального отправителя из calldata
     */
    function isTrustedForwarder(address forwarder) public view virtual returns (bool) {
        return forwarder == _trustedForwarder;
    }

    /**
     * @notice Возвращает оригинального отправителя транзакции
     * @dev Если вызывающий — trusted forwarder, извлекает адрес из последних 20 байт calldata.
     *      Адрес добавляется Relayer при вызове: abi.encodePacked(data, from).
     *      Иначе возвращает msg.sender.
     *
     *      Переопределяет ContextUpgradeable._msgSender().
     *      Используется AccessControl для проверки ролей — поэтому роли работают
     *      как для обычных, так и для мета-транзакций.
     */
    function _msgSender() internal view virtual override returns (address) {
        if (isTrustedForwarder(msg.sender) && msg.data.length >= 20) {
            // Последние 20 байт — адрес оригинального отправителя
            return address(uint160(bytes20(msg.data[msg.data.length - 20:])));
        }
        return msg.sender;
    }

    /**
     * @notice Возвращает оригинальные данные вызова
     * @dev Если вызывающий — trusted forwarder, обрезает последние 20 байт (адрес отправителя).
     *      Иначе возвращает msg.data как есть.
     *
     *      Переопределяет ContextUpgradeable._msgData().
     */
    function _msgData() internal view virtual override returns (bytes calldata) {
        if (isTrustedForwarder(msg.sender) && msg.data.length >= 20) {
            return msg.data[:msg.data.length - 20];
        }
        return msg.data;
    }

    /**
     * @notice Длина суффикса контекста для совместимости с Multicall
     * @dev 20 байт если вызывающий — trusted forwarder, 0 иначе.
     *      Переопределяет ContextUpgradeable._contextSuffixLength().
     */
    function _contextSuffixLength() internal view virtual override returns (uint256) {
        return isTrustedForwarder(msg.sender) ? 20 : 0;
    }

    /* ========== ИНИЦИАЛИЗАЦИЯ ПЕРЕХОДОВ ========== */
    /**
     * @notice Устанавливает битовые маски для конечного автомата поставки
     * @dev Допустимые переходы:
     *      Created      → Accepted, Cancelled, Disputed
     *      Accepted     → Shipped, Cancelled, Disputed
     *      Shipped      → InTransit, Disputed
     *      InTransit    → Delivered, Disputed
     *      Delivered    → QualityCheck, Disputed
     *      QualityCheck → Completed, Disputed
     *      Disputed     → Completed
     */
    function _initTransitionMasks() private {
        _transitionMask[uint8(ShipmentStatus.Created)] = uint16(
            (uint16(1) << uint8(ShipmentStatus.Accepted)) |
            (uint16(1) << uint8(ShipmentStatus.Cancelled)) |
            (uint16(1) << uint8(ShipmentStatus.Disputed))
        );

        _transitionMask[uint8(ShipmentStatus.Accepted)] = uint16(
            (uint16(1) << uint8(ShipmentStatus.Shipped)) |
            (uint16(1) << uint8(ShipmentStatus.Cancelled)) |
            (uint16(1) << uint8(ShipmentStatus.Disputed))
        );

        _transitionMask[uint8(ShipmentStatus.Shipped)] = uint16(
            (uint16(1) << uint8(ShipmentStatus.InTransit)) |
            (uint16(1) << uint8(ShipmentStatus.Disputed))
        );

        _transitionMask[uint8(ShipmentStatus.InTransit)] = uint16(
            (uint16(1) << uint8(ShipmentStatus.Delivered)) |
            (uint16(1) << uint8(ShipmentStatus.Disputed))
        );

        _transitionMask[uint8(ShipmentStatus.Delivered)] = uint16(
            (uint16(1) << uint8(ShipmentStatus.QualityCheck)) |
            (uint16(1) << uint8(ShipmentStatus.Disputed))
        );

        _transitionMask[uint8(ShipmentStatus.QualityCheck)] = uint16(
            (uint16(1) << uint8(ShipmentStatus.Completed)) |
            (uint16(1) << uint8(ShipmentStatus.Disputed))
        );

        _transitionMask[uint8(ShipmentStatus.Disputed)] = uint16(
            uint16(1) << uint8(ShipmentStatus.Completed)
        );
    }

    /* ========== МОДИФИКАТОРЫ ========== */
    /// @notice Проверяет существование поставки
    modifier shipmentExists(bytes32 _shipmentId) {
        if (_shipments[_shipmentId].createdAt == 0)
            revert ShipmentNotFound(_shipmentId);
        _;
    }

    /// @notice Проверяет, что поставка находится в указанном статусе
    modifier inStatus(bytes32 _shipmentId, ShipmentStatus _status) {
        if (_shipments[_shipmentId].status != uint8(_status))
            revert InvalidShipmentStatus(
                ShipmentStatus(_shipments[_shipmentId].status),
                _status
            );
        _;
    }

    /// @notice Проверяет существование контрагента
    modifier counterpartyExists(bytes32 _counterpartyId) {
        if (_counterparties[_counterpartyId].registeredAt == 0)
            revert CounterpartyNotFound(_counterpartyId);
        _;
    }

    /// @notice Проверяет, что контрагент активен
    modifier counterpartyActive(bytes32 _counterpartyId) {
        if (!_counterparties[_counterpartyId].isActive)
            revert CounterpartyNotActive(_counterpartyId);
        _;
    }

    /// @notice Проверяет, что фабрика токенов установлена
    modifier tokenFactorySet() {
        if (_tokenFactory == address(0)) revert TokenFactoryNotSet();
        _;
    }

    /* ========== УПРАВЛЕНИЕ ТОКЕНАМИ ЗАПАСОВ ========== */
    /// @inheritdoc ISIPoD
    function setTokenFactory(address _factory) external override onlyRole(FACTORY_ROLE) {
        if (_factory == address(0)) revert TokenFactoryNotSet();
        _tokenFactory = _factory;
    }

    /// @inheritdoc ISIPoD
    function createInventoryToken(
        string calldata _name,
        string calldata _symbol,
        string calldata _nomenclature
    ) external override onlyRole(FACTORY_ROLE) tokenFactorySet returns (address tokenAddress) {
        if (bytes(_name).length == 0) revert EmptyTokenName();
        if (bytes(_symbol).length == 0) revert EmptyTokenSymbol();

        tokenAddress = IInventoryTokenFactory(_tokenFactory).createToken(
            _name, _symbol, _nomenclature
        );

        emit InventoryTokenCreated(tokenAddress, _name, _symbol, _nomenclature);
    }

    /// @inheritdoc ISIPoD
    function getTokenFactory() external view override returns (address) {
        return _tokenFactory;
    }

    /* ========== РЕГИСТРАЦИЯ КОНТРАГЕНТОВ ========== */
    /**
     * @notice Внутренняя функция регистрации контрагента
     * @dev Избегает дублирования кода в registerSupplier/registerCarrier/registerCustomer
     * @param _name Название компании
     * @param _addr Адрес контрагента
     * @param _role Роль (SUPPLIER_ROLE, CARRIER_ROLE, CUSTOMER_ROLE)
     * @return counterpartyId Уникальный идентификатор контрагента
     */
    function _registerCounterparty(
        string calldata _name,
        address _addr,
        bytes32 _role
    ) private returns (bytes32 counterpartyId) {
        if (bytes(_name).length == 0) revert EmptyName();

        unchecked { _counterpartyCounter++; }

        // Генерация уникального ID на основе роли, счётчика, адреса и времени
        counterpartyId = keccak256(
            abi.encodePacked(_role, _counterpartyCounter, _addr, block.timestamp)
        );

        // Одна запись в storage — экономия газа
        _counterparties[counterpartyId] = Counterparty({
            id: counterpartyId,
            name: _name,
            addr: _addr,
            role: _role,
            isActive: true,
            registeredAt: uint64(block.timestamp)
        });

        // Назначаем роль адресу
        _grantRole(_role, _addr);

        emit CounterpartyRegistered(counterpartyId, _addr, _role, _name);
    }

    /// @inheritdoc ISIPoD
    function registerSupplier(string calldata _name, address _supplier)
        external override onlyRole(FACTORY_ROLE) returns (bytes32) {
        return _registerCounterparty(_name, _supplier, SUPPLIER_ROLE);
    }

    /// @inheritdoc ISIPoD
    function registerCarrier(string calldata _name, address _carrier)
        external override onlyRole(FACTORY_ROLE) returns (bytes32) {
        return _registerCounterparty(_name, _carrier, CARRIER_ROLE);
    }

    /// @inheritdoc ISIPoD
    function registerCustomer(string calldata _name, address _customer)
        external override onlyRole(FACTORY_ROLE) returns (bytes32) {
        return _registerCounterparty(_name, _customer, CUSTOMER_ROLE);
    }

    /// @inheritdoc ISIPoD
    function setCounterpartyStatus(bytes32 _id, bool _active)
        external override onlyRole(FACTORY_ROLE) counterpartyExists(_id) {
        _counterparties[_id].isActive = _active;
        emit CounterpartyStatusChanged(_id, _active, _msgSender());
    }

    /* ========== ЖИЗНЕННЫЙ ЦИКЛ ПОСТАВКИ ========== */
    /// @inheritdoc ISIPoD
    function createShipment(address _supplier, address _inventoryToken, uint256 _qty)
        external override onlyRole(FACTORY_ROLE) returns (bytes32 shipmentId) {
        if (_qty == 0) revert InvalidQuantity(_qty);

        unchecked { _shipmentCounter++; }

        // Генерация уникального ID поставки
        shipmentId = keccak256(abi.encodePacked("SHIPMENT", _shipmentCounter, _supplier, block.timestamp));

        // Заполнение структуры (группировка SSTORE для экономии газа)
        Shipment storage s = _shipments[shipmentId];
        s.id = shipmentId;
        s.supplier = _supplier;
        s.inventoryToken = _inventoryToken;
        s.quantity = _qty;
        s.status = uint8(ShipmentStatus.Created);
        s.createdAt = uint64(block.timestamp);

        // Индексация по поставщику для быстрого поиска
        _supplierShipments[_supplier].push(shipmentId);

        emit ShipmentCreated(shipmentId, _supplier, _inventoryToken, _qty);
    }

    /// @inheritdoc ISIPoD
    function acceptShipment(bytes32 _id)
        external override shipmentExists(_id) inStatus(_id, ShipmentStatus.Created)
    {
        // _msgSender() работает как для обычных tx, так и для meta-tx
        if (_shipments[_id].supplier != _msgSender()) revert NotSupplier(_msgSender());
        _transition(_id, ShipmentStatus.Accepted);
    }

    /// @inheritdoc ISIPoD
    function shipShipment(bytes32 _id, address _carrier)
        external override shipmentExists(_id) inStatus(_id, ShipmentStatus.Accepted)
    {
        if (_shipments[_id].supplier != _msgSender()) revert NotSupplier(_msgSender());
        if (!hasRole(CARRIER_ROLE, _carrier)) revert NotCarrier(_carrier);

        // Фиксируем перевозчика и время отгрузки
        _shipments[_id].carrier = _carrier;
        _shipments[_id].shippedAt = uint64(block.timestamp);
        _transition(_id, ShipmentStatus.Shipped);
    }

    /// @inheritdoc ISIPoD
    function updateTransitStatus(bytes32 _id, string calldata)
        external override shipmentExists(_id) inStatus(_id, ShipmentStatus.Shipped)
    {
        if (_shipments[_id].carrier != _msgSender()) revert NotCarrier(_msgSender());
        _transition(_id, ShipmentStatus.InTransit);
    }

    /// @inheritdoc ISIPoD
    function confirmDelivery(bytes32 _id)
        external override onlyRole(FACTORY_ROLE) shipmentExists(_id) inStatus(_id, ShipmentStatus.InTransit)
    {
        _shipments[_id].deliveredAt = uint64(block.timestamp);
        _transition(_id, ShipmentStatus.Delivered);
    }

    /// @inheritdoc ISIPoD
    function checkQuality(bytes32 _id, bool _passed, string calldata _report)
        external override onlyRole(QC_ROLE) shipmentExists(_id) inStatus(_id, ShipmentStatus.Delivered)
    {
        Shipment storage s = _shipments[_id];
        s.qualityPassed = _passed;
        s.qualityReport = _report;
        _transition(_id, ShipmentStatus.QualityCheck);

        if (_passed) {
            // Качество подтверждено — поставка завершена
            s.completedAt = uint64(block.timestamp);
            _transition(_id, ShipmentStatus.Completed);

            // Минтим токены запасов при успешной приёмке
            if (s.inventoryToken != address(0)) {
                IInventoryToken(s.inventoryToken).mint(_msgSender(), s.quantity);
                emit InventoryMinted(_id, s.inventoryToken, _msgSender(), s.quantity);
            }
        } else {
            // Брак — автоматическое открытие спора
            _transition(_id, ShipmentStatus.Disputed);
        }
    }

    /// @inheritdoc ISIPoD
    function disputeShipment(bytes32 _id, string calldata)
        external override shipmentExists(_id)
    {
        // Открыть спор может только завод или ОТК
        if (!hasRole(FACTORY_ROLE, _msgSender()) && !hasRole(QC_ROLE, _msgSender()))
            revert NotFactory(_msgSender());
        _transition(_id, ShipmentStatus.Disputed);
    }

    /// @inheritdoc ISIPoD
    function cancelShipment(bytes32 _id, string calldata)
        external override shipmentExists(_id)
    {
        ShipmentStatus current = ShipmentStatus(_shipments[_id].status);
        bool isFactory = hasRole(FACTORY_ROLE, _msgSender());
        bool isSupplier = _shipments[_id].supplier == _msgSender();

        // Отменить может завод или поставщик
        if (!isFactory && !isSupplier) revert NotFactory(_msgSender());

        // Отмена возможна только из статусов Created или Accepted
        if (current != ShipmentStatus.Created && current != ShipmentStatus.Accepted)
            revert InvalidTransition(current, ShipmentStatus.Cancelled);

        _transition(_id, ShipmentStatus.Cancelled);
    }

    /* ========== ЗАПРОСЫ ========== */
    /// @inheritdoc ISIPoD
    function getShipment(bytes32 _id) external view override shipmentExists(_id) returns (Shipment memory) {
        return _shipments[_id];
    }

    /// @inheritdoc ISIPoD
    function getCounterparty(bytes32 _id) external view override counterpartyExists(_id) returns (Counterparty memory) {
        return _counterparties[_id];
    }

    /// @inheritdoc ISIPoD
    function getShipmentCount() external view override returns (uint256) {
        return _shipmentCounter;
    }

    /// @inheritdoc ISIPoD
    function getCounterpartyCount() external view override returns (uint256) {
        return _counterpartyCounter;
    }

    /// @inheritdoc ISIPoD
    function getShipmentsBySupplier(address _s) external view override returns (bytes32[] memory) {
        return _supplierShipments[_s];
    }

    /* ========== ВНУТРЕННИЕ ФУНКЦИИ ========== */
    /**
     * @notice Выполняет переход между статусами поставки
     * @dev Проверяет допустимость перехода через битовую маску.
     *      Одна битовая операция AND вместо двойного поиска в маппинге.
     * @param _id Идентификатор поставки
     * @param _to Целевой статус
     */
    function _transition(bytes32 _id, ShipmentStatus _to) private {
        uint8 from = _shipments[_id].status;
        uint8 to = uint8(_to);

        // Проверка через битовую маску: если бит не установлен — переход запрещён
        if (_transitionMask[from] & (uint16(1) << to) == 0)
            revert InvalidTransition(ShipmentStatus(from), _to);

        _shipments[_id].status = to;
        emit ShipmentStatusChanged(_id, ShipmentStatus(from), _to, _msgSender());
    }
}