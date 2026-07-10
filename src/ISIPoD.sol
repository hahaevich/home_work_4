// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

/**
 * @title ISIPoD — Smart Inventory & Proof-of-Delivery
 * @notice Интерфейс децентрализованной системы управления запасами и поставками
 *
 * @dev Система позволяет заводу отслеживать полный жизненный цикл поставки:
 *      от создания заказа до приёмки и проверки качества.
 *
 *      Ролевая модель (6 ролей):
 *      - FACTORY_ROLE  — завод, администратор системы
 *      - SUPPLIER_ROLE — поставщик сырья/комплектующих
 *      - CARRIER_ROLE  — перевозчик (логистическая компания)
 *      - QC_ROLE       — отдел технического контроля
 *      - CUSTOMER_ROLE — заказчик (получатель готовой продукции)
 *      - RELAYER_ROLE  — ретранслятор мета-транзакций
 *
 *      Жизненный цикл поставки (9 статусов):
 *      Created → Accepted → Shipped → InTransit → Delivered → QualityCheck
 *          ↓          ↓                                          ↓
 *      Cancelled  Cancelled                                 Completed
 *                                                               ↓
 *      Спор (Disputed) можно открыть из любого статуса,    Disputed → Completed
 *      кроме Completed и Cancelled.
 *
 *      Интеграция с токенами запасов:
 *      - Factory создаёт ERC20-токены для каждой номенклатуры
 *      - При успешной приёмке (Completed) минтится соответствующее количество токенов
 *      - При списании в производство токены сжигаются
 */
interface ISIPoD {
    /* ========== РОЛИ ========== */
    /// @notice Завод — администратор: регистрирует контрагентов, создаёт поставки и токены запасов
    function FACTORY_ROLE() external view returns (bytes32);

    /// @notice Поставщик — принимает заказы, фиксирует отгрузку
    function SUPPLIER_ROLE() external view returns (bytes32);

    /// @notice Перевозчик — обновляет статус транспортировки
    function CARRIER_ROLE() external view returns (bytes32);

    /// @notice ОТК — проверяет качество поставки
    function QC_ROLE() external view returns (bytes32);

    /// @notice Заказчик — получатель готовой продукции
    function CUSTOMER_ROLE() external view returns (bytes32);

    /// @notice Relayer — отправляет мета-транзакции (зарезервировано для шага 4)
    function RELAYER_ROLE() external view returns (bytes32);

    /* ========== ПЕРЕЧИСЛЕНИЯ ========== */
    /**
     * @notice Статусы поставки
     * @dev Переходы контролируются битовыми масками в реализации:
     *      0. Created      — заказ создан заводом
     *      1. Accepted     — поставщик принял заказ
     *      2. Shipped      — поставщик отгрузил товар, назначен перевозчик
     *      3. InTransit    — перевозчик везёт груз
     *      4. Delivered    — груз доставлен на склад завода
     *      5. QualityCheck — ОТК проверяет качество
     *      6. Completed    — поставка успешно завершена
     *      7. Disputed     — открыт спор (вручную или автоматически при браке)
     *      8. Cancelled    — поставка отменена
     */
    enum ShipmentStatus {
        Created,
        Accepted,
        Shipped,
        InTransit,
        Delivered,
        QualityCheck,
        Completed,
        Disputed,
        Cancelled
    }

    /* ========== СТРУКТУРЫ ========== */
    /**
     * @notice Информация о поставке
     * @dev Поля упакованы для экономии газа:
     *      - status (uint8) и qualityPassed (bool) — в одном слоте
     *      - createdAt, shippedAt, deliveredAt, completedAt — uint64 в одном слоте
     * @param id                 Уникальный идентификатор поставки
     * @param supplier           Адрес поставщика
     * @param carrier            Адрес перевозчика (заполняется при отгрузке)
     * @param customer           Адрес заказчика (для будущих расширений)
     * @param inventoryToken     Адрес токена запасов (номенклатура товара)
     * @param quantity           Количество товара
     * @param status             Текущий статус поставки
     * @param createdAt          Время создания заказа (uint64)
     * @param shippedAt          Время отгрузки (uint64)
     * @param deliveredAt        Время доставки на склад (uint64)
     * @param completedAt        Время завершения поставки (uint64)
     * @param qualityPassed      Пройден ли контроль качества
     * @param qualityReport      Отчёт ОТК о проверке качества
     */
    struct Shipment {
        bytes32 id;
        address supplier;
        address carrier;
        address customer;
        address inventoryToken;
        uint256 quantity;
        uint8 status;
        bool qualityPassed;
        uint64 createdAt;
        uint64 shippedAt;
        uint64 deliveredAt;
        uint64 completedAt;
        string qualityReport;
    }

    /**
     * @notice Информация о контрагенте
     * @dev Контрагент — это поставщик, перевозчик или заказчик.
     *      Каждый имеет роль и может быть деактивирован.
     * @param id            Уникальный идентификатор контрагента
     * @param name          Название компании
     * @param addr          Адрес в блокчейне
     * @param role          Роль (SUPPLIER_ROLE, CARRIER_ROLE, CUSTOMER_ROLE)
     * @param isActive      Активен ли контрагент
     * @param registeredAt  Время регистрации (uint64)
     */
    struct Counterparty {
        bytes32 id;
        string name;
        address addr;
        bytes32 role;
        bool isActive;
        uint64 registeredAt;
    }

    /* ========== ОШИБКИ ========== */
    /// @notice Поставка с указанным ID не найдена
    error ShipmentNotFound(bytes32 shipmentId);

    /// @notice Поставка находится не в том статусе, который требуется для операции
    error InvalidShipmentStatus(ShipmentStatus current, ShipmentStatus required);

    /// @notice Переход между статусами запрещён правилами
    error InvalidTransition(ShipmentStatus from, ShipmentStatus to);

    /// @notice Контрагент с указанным ID не найден
    error CounterpartyNotFound(bytes32 counterpartyId);

    /// @notice Контрагент деактивирован, операции с ним запрещены
    error CounterpartyNotActive(bytes32 counterpartyId);

    /// @notice Вызывающий не является поставщиком для данной поставки
    error NotSupplier(address caller);

    /// @notice Вызывающий не является перевозчиком для данной поставки
    error NotCarrier(address caller);

    /// @notice Вызывающий не имеет роли ОТК
    error NotQC(address caller);

    /// @notice Вызывающий не является заказчиком
    error NotCustomer(address caller);

    /// @notice Вызывающий не является заводом
    error NotFactory(address caller);

    /// @notice Количество товара должно быть больше нуля
    error InvalidQuantity(uint256 quantity);

    /// @notice Название контрагента не может быть пустым
    error EmptyName();

    /// @notice Адрес фабрики токенов не установлен
    error TokenFactoryNotSet();

    /// @notice Нельзя создать токен с пустым именем
    error EmptyTokenName();

    /// @notice Нельзя создать токен с пустым символом
    error EmptyTokenSymbol();

    /* ========== СОБЫТИЯ ========== */
    /**
     * @notice Зарегистрирован новый контрагент
     * @param counterpartyId Уникальный ID контрагента
     * @param addr          Адрес в блокчейне
     * @param role          Назначенная роль
     * @param name          Название компании
     */
    event CounterpartyRegistered(
        bytes32 indexed counterpartyId,
        address indexed addr,
        bytes32 indexed role,
        string name
    );

    /**
     * @notice Создана новая поставка
     * @param shipmentId       Уникальный ID поставки
     * @param supplier         Адрес поставщика
     * @param inventoryToken   Адрес токена запасов
     * @param quantity         Количество товара
     */
    event ShipmentCreated(
        bytes32 indexed shipmentId,
        address indexed supplier,
        address indexed inventoryToken,
        uint256 quantity
    );

    /**
     * @notice Изменился статус поставки
     * @param shipmentId Уникальный ID поставки
     * @param from       Предыдущий статус
     * @param to         Новый статус
     * @param actor      Кто выполнил переход
     */
    event ShipmentStatusChanged(
        bytes32 indexed shipmentId,
        ShipmentStatus from,
        ShipmentStatus to,
        address indexed actor
    );

    /**
     * @notice Изменился статус активности контрагента
     * @param counterpartyId Уникальный ID контрагента
     * @param isActive       Новый статус активности
     * @param actor          Кто выполнил изменение
     */
    event CounterpartyStatusChanged(
        bytes32 indexed counterpartyId,
        bool isActive,
        address indexed actor
    );

    /**
     * @notice Создан новый токен запасов через Factory
     * @param tokenAddress Адрес созданного токена
     * @param name         Название токена
     * @param symbol       Символ токена
     * @param nomenclature Номенклатура товара
     */
    event InventoryTokenCreated(
        address indexed tokenAddress,
        string name,
        string symbol,
        string nomenclature
    );

    /**
     * @notice Токены запасов выпущены при успешной приёмке
     * @param shipmentId    ID поставки
     * @param token         Адрес токена
     * @param recipient     Получатель токенов
     * @param amount        Количество выпущенных токенов
     */
    event InventoryMinted(
        bytes32 indexed shipmentId,
        address indexed token,
        address indexed recipient,
        uint256 amount
    );

    /* ========== РЕГИСТРАЦИЯ КОНТРАГЕНТОВ ========== */
    /**
     * @notice Зарегистрировать нового поставщика
     * @param _name     Название компании
     * @param _supplier Адрес поставщика
     * @return counterpartyId Уникальный ID созданного контрагента
     * @dev Только FACTORY_ROLE. Адрес получает роль SUPPLIER_ROLE.
     */
    function registerSupplier(
        string calldata _name,
        address _supplier
    ) external returns (bytes32 counterpartyId);

    /**
     * @notice Зарегистрировать нового перевозчика
     * @param _name    Название компании
     * @param _carrier Адрес перевозчика
     * @return counterpartyId Уникальный ID созданного контрагента
     * @dev Только FACTORY_ROLE. Адрес получает роль CARRIER_ROLE.
     */
    function registerCarrier(
        string calldata _name,
        address _carrier
    ) external returns (bytes32 counterpartyId);

    /**
     * @notice Зарегистрировать нового заказчика
     * @param _name     Название компании
     * @param _customer Адрес заказчика
     * @return counterpartyId Уникальный ID созданного контрагента
     * @dev Только FACTORY_ROLE. Адрес получает роль CUSTOMER_ROLE.
     */
    function registerCustomer(
        string calldata _name,
        address _customer
    ) external returns (bytes32 counterpartyId);

    /**
     * @notice Активировать или деактивировать контрагента
     * @param _counterpartyId ID контрагента
     * @param _isActive       true — активировать, false — деактивировать
     * @dev Только FACTORY_ROLE. Деактивированный контрагент не может выполнять операции.
     */
    function setCounterpartyStatus(
        bytes32 _counterpartyId,
        bool _isActive
    ) external;

    /* ========== УПРАВЛЕНИЕ ТОКЕНАМИ ЗАПАСОВ ========== */
    /**
     * @notice Установить адрес фабрики токенов запасов
     * @param _factory Адрес контракта InventoryTokenFactory
     * @dev Только FACTORY_ROLE. Вызывается один раз после деплоя фабрики.
     */
    function setTokenFactory(address _factory) external;

    /**
     * @notice Создать новый токен запасов через Factory
     * @param _name          Название токена ERC20
     * @param _symbol        Символ токена ERC20
     * @param _nomenclature  Номенклатура товара
     * @return tokenAddress Адрес созданного токена
     * @dev Только FACTORY_ROLE. Вызывает Factory.createToken().
     */
    function createInventoryToken(
        string calldata _name,
        string calldata _symbol,
        string calldata _nomenclature
    ) external returns (address tokenAddress);

    /**
     * @notice Получить адрес фабрики токенов
     * @return Адрес InventoryTokenFactory
     */
    function getTokenFactory() external view returns (address);

    /* ========== ЖИЗНЕННЫЙ ЦИКЛ ПОСТАВКИ ========== */
    /**
     * @notice Создать заказ на поставку
     * @param _supplier         Адрес поставщика
     * @param _inventoryToken   Адрес токена запасов (номенклатура товара)
     * @param _quantity         Количество товара
     * @return shipmentId Уникальный ID созданной поставки
     * @dev Только FACTORY_ROLE. Статус: Created.
     */
    function createShipment(
        address _supplier,
        address _inventoryToken,
        uint256 _quantity
    ) external returns (bytes32 shipmentId);

    /**
     * @notice Поставщик принимает заказ
     * @param _shipmentId ID поставки
     * @dev Только поставщик, указанный в поставке. Статус: Created → Accepted.
     */
    function acceptShipment(bytes32 _shipmentId) external;

    /**
     * @notice Поставщик фиксирует отгрузку и назначает перевозчика
     * @param _shipmentId ID поставки
     * @param _carrier    Адрес перевозчика (должен иметь роль CARRIER_ROLE)
     * @dev Только поставщик. Статус: Accepted → Shipped. Фиксирует время отгрузки.
     */
    function shipShipment(
        bytes32 _shipmentId,
        address _carrier
    ) external;

    /**
     * @notice Перевозчик обновляет статус транспортировки
     * @param _shipmentId ID поставки
     * @param _location   Текущее местоположение груза (произвольная строка)
     * @dev Только перевозчик, назначенный в поставке. Статус: Shipped → InTransit.
     */
    function updateTransitStatus(
        bytes32 _shipmentId,
        string calldata _location
    ) external;

    /**
     * @notice Склад завода подтверждает доставку груза
     * @param _shipmentId ID поставки
     * @dev Только FACTORY_ROLE. Статус: InTransit → Delivered. Фиксирует время доставки.
     */
    function confirmDelivery(bytes32 _shipmentId) external;

    /**
     * @notice ОТК проверяет качество поставки
     * @param _shipmentId ID поставки
     * @param _passed     true — качество подтверждено, false — обнаружен брак
     * @param _report     Текстовый отчёт о проверке
     * @dev Только QC_ROLE.
     *      Статус: Delivered → QualityCheck.
     *      Если _passed: QualityCheck → Completed + минтинг токенов запасов.
     *      Если !_passed: QualityCheck → Disputed (автоматическое открытие спора).
     */
    function checkQuality(
        bytes32 _shipmentId,
        bool _passed,
        string calldata _report
    ) external;

    /**
     * @notice Открыть спор по поставке вручную
     * @param _shipmentId ID поставки
     * @param _reason     Причина спора
     * @dev Только FACTORY_ROLE или QC_ROLE.
     *      Статус: любой (кроме Completed и Cancelled) → Disputed.
     */
    function disputeShipment(
        bytes32 _shipmentId,
        string calldata _reason
    ) external;

    /**
     * @notice Отменить поставку
     * @param _shipmentId ID поставки
     * @param _reason     Причина отмены
     * @dev Только FACTORY_ROLE или поставщик, указанный в поставке.
     *      Статус: Created или Accepted → Cancelled.
     */
    function cancelShipment(
        bytes32 _shipmentId,
        string calldata _reason
    ) external;

    /* ========== ЗАПРОСЫ ========== */
    /**
     * @notice Получить информацию о поставке
     * @param _shipmentId ID поставки
     * @return Shipment Структура с полной информацией о поставке
     */
    function getShipment(bytes32 _shipmentId) external view returns (Shipment memory);

    /**
     * @notice Получить информацию о контрагенте
     * @param _counterpartyId ID контрагента
     * @return Counterparty Структура с полной информацией о контрагенте
     */
    function getCounterparty(bytes32 _counterpartyId) external view returns (Counterparty memory);

    /**
     * @notice Получить общее количество поставок в системе
     * @return Количество созданных поставок
     */
    function getShipmentCount() external view returns (uint256);

    /**
     * @notice Получить общее количество зарегистрированных контрагентов
     * @return Количество контрагентов
     */
    function getCounterpartyCount() external view returns (uint256);

    /**
     * @notice Получить все поставки конкретного поставщика
     * @param _supplier Адрес поставщика
     * @return Массив ID поставок
     */
    function getShipmentsBySupplier(address _supplier) external view returns (bytes32[] memory);
}