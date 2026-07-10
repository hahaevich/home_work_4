// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

/**
 * @title IInventoryTokenFactory
 * @notice Интерфейс Factory для создания клонированных токенов запасов
 *
 * @dev Фабрика создаёт минимальные прокси (EIP-1167) на основе шаблона InventoryToken.
 *      Каждый клон представляет отдельную номенклатуру товара.
 *
 *      Преимущества клонирования:
 *      - Деплой клона стоит ~50 000 газа против ~1 200 000 за полный деплой
 *      - Все клоны используют одну логику — обновление шаблона обновляет всех
 *      - Каждый токен изолирован: свои балансы, свой permit-домен
 *
 *      Использование:
 *      1. Завод деплоит InventoryToken (шаблон)
 *      2. Завод деплоит InventoryTokenFactory с адресом шаблона
 *      3. Для каждой номенклатуры вызывается createToken → создаётся клон
 *      4. Клон инициализируется с именем, символом и номенклатурой
 */
interface IInventoryTokenFactory {
    /* ========== ОШИБКИ ========== */
    /// @notice Вызывающий не имеет прав администратора фабрики
    error NotFactoryAdmin(address caller);

    /// @notice Адрес имплементации не задан (нулевой адрес)
    error ImplementationNotSet();

    /// @notice Нельзя создать токен с пустым именем
    error EmptyTokenName();

    /// @notice Нельзя создать токен с пустым символом
    error EmptyTokenSymbol();

    /* ========== ФУНКЦИИ ========== */
    /**
     * @notice Адрес шаблона (implementation) для клонирования
     * @return Адрес контракта InventoryToken, используемого как шаблон
     */
    function implementation() external view returns (address);

    /**
     * @notice Создать новый токен запасов
     * @param _name          Название токена ERC20 (например, "Steel 09G2S")
     * @param _symbol        Символ токена ERC20 (например, "STL09G2S")
     * @param _nomenclature  Номенклатура товара (например, "Сталь 09Г2С ГОСТ 19281-2014")
     * @return tokenAddress Адрес созданного токена-клона
     * @dev Создаёт минимальный прокси (EIP-1167) и инициализирует его.
     *      Администратором токена становится вызывающий (завод).
     */
    function createToken(
        string calldata _name,
        string calldata _symbol,
        string calldata _nomenclature
    ) external returns (address tokenAddress);

    /**
     * @notice Получить все созданные токены
     * @return Массив адресов токенов
     */
    function getTokens() external view returns (address[] memory);

    /**
     * @notice Получить количество созданных токенов
     * @return Количество токенов, созданных фабрикой
     */
    function getTokenCount() external view returns (uint256);

    /**
     * @notice Проверить, создан ли токен этой фабрикой
     * @param _token Адрес токена для проверки
     * @return true если токен создан этой фабрикой
     */
    function isFactoryToken(address _token) external view returns (bool);

    /* ========== СОБЫТИЯ ========== */
    /**
     * @notice Создан новый токен запасов
     * @param tokenAddress  Адрес созданного токена-клона
     * @param name          Название токена
     * @param symbol        Символ токена
     * @param nomenclature  Номенклатура товара
     * @param creator       Адрес создателя (завод)
     */
    event TokenCreated(
        address indexed tokenAddress,
        string name,
        string symbol,
        string nomenclature,
        address indexed creator
    );
}