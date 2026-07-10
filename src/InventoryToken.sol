// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC20PermitUpgradeable.sol";
import "./IInventoryToken.sol";

/**
 * @title InventoryToken
 * @notice Токен запасов — шаблон для клонирования через Factory
 *
 * @dev Каждый экземпляр представляет конкретную номенклатуру товара.
 *      Использует ERC20PermitUpgradeable (ERC20 + Permit + EIP-712).
 *
 *      Особенности:
 *      - Initializable вместо конструктора (для клонирования через EIP-1167)
 *      - Только завод может минтить и жечь токены
 *      - Permit (ERC-2612) для бесшовных платежей без approve
 *      - Хранит название номенклатуры для учёта
 *
 *      Газ-оптимизации:
 *      - calldata для входных строк
 *      - Одинарный SLOAD для factory
 *      - ERC20Permit для отказа от отдельных approve-транзакций
 *
 *      Наследование:
 *      - IInventoryToken — интерфейс с кастомными ошибками и событиями
 *      - ERC20PermitUpgradeable — включает ERC20, Permit, EIP-712, Initializable
 */
contract InventoryToken is IInventoryToken, ERC20PermitUpgradeable {
    /* ========== ХРАНИЛИЩЕ ========== */
    /**
     * @notice Адрес завода-владельца токена
     * @dev Только этот адрес может минтить и жечь токены.
     *      Устанавливается один раз при инициализации.
     */
    address private _factory;

    /**
     * @notice Номенклатура товара
     * @dev Например: "Сталь 09Г2С ГОСТ 19281-2014"
     *      Используется для учёта и отображения в интерфейсах.
     */
    string private _nomenclature;

    /* ========== КОНСТРУКТОР ========== */
    /**
     * @notice Блокирует инициализацию логического контракта
     * @dev Защита от атак через незаинициализированный контракт-шаблон.
     *      При клонировании инициализация происходит через initialize().
     */
    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /* ========== ИНИЦИАЛИЗАЦИЯ ========== */
    /**
     * @notice Инициализация токена
     * @param _name          Название токена ERC20 (например, "Steel 09G2S")
     * @param _symbol        Символ токена ERC20 (например, "STL09G2S")
     * @param _factoryAddr   Адрес завода-владельца (будет иметь права mint/burn)
     * @param _nomenclature_ Номенклатура товара (например, "Сталь 09Г2С ГОСТ 19281-2014")
     *
     * @dev Вызывается Factory сразу после клонирования.
     *      Может быть вызвана только один раз благодаря initializer.
     *
     *      Шаги инициализации:
     *      1. Инициализация ERC20 с именем и символом
     *      2. Инициализация ERC20Permit (EIP-712 домен для подписей)
     *      3. Установка владельца и номенклатуры
     */
    function initialize(
        string calldata _name,
        string calldata _symbol,
        address _factoryAddr,
        string calldata _nomenclature_
    ) external override initializer {
        __ERC20_init(_name, _symbol);
        __ERC20Permit_init(_name);

        _factory = _factoryAddr;
        _nomenclature = _nomenclature_;
    }

    /* ========== ЗАПРОСЫ ========== */
    /// @inheritdoc IInventoryToken
    function factory() external view override returns (address) {
        return _factory;
    }

    /// @inheritdoc IInventoryToken
    function nomenclature() external view override returns (string memory) {
        return _nomenclature;
    }

    /**
     * @notice Получить nonce для permit-подписи
     * @param owner Адрес владельца токенов
     * @return Текущий nonce
     * @dev Переопределяет функцию из IERC20Permit и ERC20PermitUpgradeable.
     *      Необходимо для разрешения конфликта наследования.
     */
    function nonces(address owner)
        public
        view
        override(IERC20Permit, ERC20PermitUpgradeable)
        returns (uint256)
    {
        return super.nonces(owner);
    }

    /* ========== MINT / BURN ========== */
    /**
     * @notice Выпустить токены (поставка принята на склад)
     * @param _to     Адрес получателя токенов (обычно склад завода)
     * @param _amount Количество токенов (должно быть > 0)
     *
     * @dev Только завод.
     *      Вызывается при успешной приёмке поставки.
     *      Эмитит событие InventoryMinted (поставщик = address(0), т.к. неизвестен).
     */
    function mint(address _to, uint256 _amount) external override {
        if (msg.sender != _factory) revert NotFactory(msg.sender);
        if (_amount == 0) revert ZeroAmount();

        _mint(_to, _amount);

        emit InventoryMinted(address(0), _to, _amount, bytes32(0));
    }

    /**
     * @notice Сжечь токены (списание в производство)
     * @param _from   Адрес, с которого списываются токены
     * @param _amount Количество токенов (должно быть > 0)
     *
     * @dev Только завод.
     *      Предварительно требует approve или permit от _from.
     *      Вызывается при передаче сырья в цех.
     *      Эмитит событие InventoryBurned с пустым назначением.
     */
    function burn(address _from, uint256 _amount) external override {
        if (msg.sender != _factory) revert NotFactory(msg.sender);
        if (_amount == 0) revert ZeroAmount();

        _burn(_from, _amount);

        emit InventoryBurned(msg.sender, _amount, "");
    }

    /**
     * @notice Сжечь токены с указанием назначения
     * @param _from    Адрес списания
     * @param _amount  Количество токенов
     * @param _purpose Назначение списания (например, "Цех №3, заказ 456")
     *
     * @dev Только завод.
     *      Расширенная версия burn() с указанием цели для аудита.
     *      Эмитит событие InventoryBurned с указанным назначением.
     */
    function burnWithPurpose(
        address _from,
        uint256 _amount,
        string calldata _purpose
    ) external {
        if (msg.sender != _factory) revert NotFactory(msg.sender);
        if (_amount == 0) revert ZeroAmount();

        _burn(_from, _amount);

        emit InventoryBurned(msg.sender, _amount, _purpose);
    }
}