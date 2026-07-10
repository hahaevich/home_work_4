// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "@openzeppelin/contracts/proxy/Clones.sol";
import "./IInventoryTokenFactory.sol";
import "./IInventoryToken.sol";

/**
 * @title InventoryTokenFactory
 * @notice Factory для создания клонированных токенов запасов
 *
 * @dev Использует EIP-1167 (минимальные прокси) через библиотеку Clones от OpenZeppelin.
 *      Каждый клон — отдельный ERC20-токен с permit для конкретной номенклатуры.
 *
 *      Газ-оптимизации:
 *      - Clones.clone вместо new — экономия ~1 150 000 газа на каждом токене
 *      - calldata для входных строк
 *      - Один SSTORE для записи в массив (токены редко создаются)
 *      - mapping для быстрой проверки isFactoryToken (вместо обхода массива)
 *      - unchcecked для безопасного инкремента счётчика
 */
contract InventoryTokenFactory is IInventoryTokenFactory {
    /* ========== ХРАНИЛИЩЕ ========== */
    /// @notice Адрес шаблона (implementation) для клонирования
    address private immutable _implementation;

    /// @notice Список всех созданных токенов
    address[] private _tokens;

    /// @notice Проверка: создан ли токен этой фабрикой
    mapping(address => bool) private _isFactoryToken;

    /* ========== КОНСТРУКТОР ========== */
    /**
     * @notice Создаёт фабрику с привязкой к шаблону токена
     * @param _impl Адрес контракта InventoryToken (шаблон для клонирования)
     * @dev Адрес шаблона сохраняется в immutable — экономия газа при каждом чтении
     */
    constructor(address _impl) {
        if (_impl == address(0)) revert ImplementationNotSet();
        _implementation = _impl;
    }

    /* ========== ЗАПРОСЫ ========== */
    /// @inheritdoc IInventoryTokenFactory
    function implementation() external view override returns (address) {
        return _implementation;
    }

    /// @inheritdoc IInventoryTokenFactory
    function getTokens() external view override returns (address[] memory) {
        return _tokens;
    }

    /// @inheritdoc IInventoryTokenFactory
    function getTokenCount() external view override returns (uint256) {
        return _tokens.length;
    }

    /// @inheritdoc IInventoryTokenFactory
    function isFactoryToken(address _token) external view override returns (bool) {
        return _isFactoryToken[_token];
    }

    /* ========== СОЗДАНИЕ ТОКЕНА ========== */
    /**
     * @notice Создать новый токен запасов
     * @param _name          Название токена ERC20
     * @param _symbol        Символ токена ERC20
     * @param _nomenclature  Номенклатура товара
     * @return tokenAddress Адрес созданного токена-клона
     *
     * @dev Шаги:
     *      1. Клонирование шаблона через Clones.clone (EIP-1167)
     *      2. Инициализация клона: name, symbol, factory (= msg.sender), nomenclature
     *      3. Сохранение в списке и маппинге
     *      4. Эмит события TokenCreated
     */
    function createToken(
        string calldata _name,
        string calldata _symbol,
        string calldata _nomenclature
    ) external override returns (address tokenAddress) {
        // Проверки входных данных
        if (bytes(_name).length == 0) revert EmptyTokenName();
        if (bytes(_symbol).length == 0) revert EmptyTokenSymbol();

        // Клонирование шаблона — дешёвый деплой (~50k газа)
        tokenAddress = Clones.clone(_implementation);

        // Инициализация клона
        IInventoryToken(tokenAddress).initialize(
            _name,
            _symbol,
            msg.sender,        // завод — владелец токена
            _nomenclature
        );

        // Сохранение в списке и маппинге
        _tokens.push(tokenAddress);
        _isFactoryToken[tokenAddress] = true;

        emit TokenCreated(tokenAddress, _name, _symbol, _nomenclature, msg.sender);
    }
}