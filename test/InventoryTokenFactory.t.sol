// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "../src/InventoryToken.sol";
import "../src/InventoryTokenFactory.sol";

/**
 * @title InventoryTokenFactoryTest
 * @notice Unit-тесты для фабрики токенов запасов (InventoryTokenFactory)
 *
 * @dev Проверяет:
 *      - Деплой фабрики с шаблоном токена
 *      - Создание клонов через EIP-1167 (Clones.clone)
 *      - Инициализацию клонов (name, symbol, factory, nomenclature)
 *      - Учёт созданных токенов (getTokens, getTokenCount, isFactoryToken)
 *      - Независимость балансов разных клонов
 *      - Ошибки валидации (пустое имя, пустой символ, нулевой шаблон)
 *      - Эмит события TokenCreated
 */
contract InventoryTokenFactoryTest is Test {
    /// @notice Экземпляр фабрики
    InventoryTokenFactory public factory;

    /// @notice Шаблон токена (implementation для клонирования)
    InventoryToken public implementation;

    /// @notice Администратор (завод)
    address public admin;

    /* ========== НАЧАЛЬНАЯ НАСТРОЙКА ========== */
    /**
     * @notice Деплой шаблона токена и фабрики
     * @dev Шаблон блокирует инициализацию через _disableInitializers()
     */
    function setUp() public {
        admin = makeAddr("admin");

        // Деплоим шаблон токена (логический контракт, не инициализирован)
        implementation = new InventoryToken();

        // Деплоим фабрику с привязкой к шаблону
        factory = new InventoryTokenFactory(address(implementation));
    }

    /* ========== ДЕПЛОЙ ========== */
    /**
     * @notice Проверка начального состояния фабрики
     * @dev Фабрика должна хранить адрес шаблона и иметь пустой список токенов
     */
    function test_Deployment() public view {
        assertEq(factory.implementation(), address(implementation));
        assertEq(factory.getTokenCount(), 0);
        assertEq(factory.getTokens().length, 0);
    }

    /**
     * @notice Нельзя задеплоить фабрику с нулевым адресом шаблона
     * @dev Конструктор проверяет, что _impl != address(0)
     */
    function test_Revert_Deployment_ZeroImplementation() public {
        vm.expectRevert(IInventoryTokenFactory.ImplementationNotSet.selector);
        new InventoryTokenFactory(address(0));
    }

    /* ========== СОЗДАНИЕ ТОКЕНА ========== */
    /**
     * @notice Успешное создание токена запасов
     * @dev Проверяет:
     *      - Создание клона (адрес не нулевой)
     *      - Учёт на фабрике (isFactoryToken, getTokenCount, getTokens)
     *      - Инициализацию клона (name, symbol, nomenclature, factory)
     */
    function test_CreateToken() public {
        vm.prank(admin);
        address tokenAddr = factory.createToken("Steel 09G2S", "STL", unicode"Сталь 09Г2С ГОСТ");

        // Адрес создан
        assertTrue(tokenAddr != address(0));

        // Учёт на фабрике
        assertTrue(factory.isFactoryToken(tokenAddr));
        assertEq(factory.getTokenCount(), 1);
        assertEq(factory.getTokens()[0], tokenAddr);

        // Параметры токена:
        // name и symbol — через IERC20Metadata (есть в ERC20, но не в IERC20)
        assertEq(IERC20Metadata(tokenAddr).name(), "Steel 09G2S");
        assertEq(IERC20Metadata(tokenAddr).symbol(), "STL");

        // nomenclature и factory — через IInventoryToken
        assertEq(IInventoryToken(tokenAddr).nomenclature(), unicode"Сталь 09Г2С ГОСТ");
        assertEq(IInventoryToken(tokenAddr).factory(), admin);
    }

    /**
     * @notice Создание нескольких токенов — каждый клон уникален
     * @dev Проверяет, что адреса не повторяются и все учтены на фабрике
     */
    function test_CreateMultipleTokens() public {
        vm.startPrank(admin);

        address steel = factory.createToken("Steel", "STL", unicode"Сталь");
        address copper = factory.createToken("Copper", "CPR", unicode"Медь");
        address aluminum = factory.createToken("Aluminum", "ALM", unicode"Алюминий");

        vm.stopPrank();

        // Все адреса разные (каждый клон — новый контракт)
        assertTrue(steel != copper);
        assertTrue(copper != aluminum);
        assertTrue(steel != aluminum);

        // Все учтены на фабрике
        assertEq(factory.getTokenCount(), 3);
        assertTrue(factory.isFactoryToken(steel));
        assertTrue(factory.isFactoryToken(copper));
        assertTrue(factory.isFactoryToken(aluminum));
    }

    /* ========== ОШИБКИ ВАЛИДАЦИИ ========== */
    /**
     * @notice Нельзя создать токен с пустым именем
     * @dev Пустая строка имени отклоняется на уровне фабрики
     */
    function test_Revert_CreateToken_EmptyName() public {
        vm.prank(admin);
        vm.expectRevert(IInventoryTokenFactory.EmptyTokenName.selector);
        factory.createToken("", "STL", unicode"Сталь");
    }

    /**
     * @notice Нельзя создать токен с пустым символом
     * @dev Пустая строка символа отклоняется на уровне фабрики
     */
    function test_Revert_CreateToken_EmptySymbol() public {
        vm.prank(admin);
        vm.expectRevert(IInventoryTokenFactory.EmptyTokenSymbol.selector);
        factory.createToken("Steel", "", unicode"Сталь");
    }

    /* ========== УЧЁТ ТОКЕНОВ ========== */
    /**
     * @notice Сторонний токен не признаётся фабричным
     * @dev isFactoryToken возвращает false для любого адреса, не созданного фабрикой
     */
    function test_IsFactoryToken_ReturnsFalseForUnknown() public view {
        assertFalse(factory.isFactoryToken(address(0x123)));
        assertFalse(factory.isFactoryToken(address(implementation))); // даже шаблон — не фабричный токен
    }

    /**
     * @notice getTokens возвращает все токены в порядке создания
     * @dev Порядок важен для индексации и отображения в интерфейсе
     */
    function test_GetTokens_OrderIsPreserved() public {
        vm.startPrank(admin);

        address first = factory.createToken("First", "FST", unicode"Первый");
        address second = factory.createToken("Second", "SND", unicode"Второй");
        address third = factory.createToken("Third", "TRD", unicode"Третий");

        vm.stopPrank();

        address[] memory tokens = factory.getTokens();
        assertEq(tokens.length, 3);
        assertEq(tokens[0], first);
        assertEq(tokens[1], second);
        assertEq(tokens[2], third);
    }

    /* ========== НЕЗАВИСИМОСТЬ КЛОНОВ ========== */
    /**
     * @notice Балансы разных клонов не пересекаются
     * @dev Минт на tokenA не влияет на баланс tokenB.
     *      Каждый клон — изолированный ERC20-контракт.
     */
    function test_ClonesAreIndependent() public {
        vm.startPrank(admin);

        address tokenA = factory.createToken("Token A", "TKA", unicode"Токен A");
        address tokenB = factory.createToken("Token B", "TKB", unicode"Токен B");

        // Миним 100 токенов на tokenA
        IInventoryToken(tokenA).mint(admin, 100);

        vm.stopPrank();

        // Балансы независимы: tokenA имеет 100, tokenB — 0
        assertEq(IInventoryToken(tokenA).balanceOf(admin), 100);
        assertEq(IInventoryToken(tokenB).balanceOf(admin), 0);
        assertEq(IInventoryToken(tokenA).totalSupply(), 100);
        assertEq(IInventoryToken(tokenB).totalSupply(), 0);
    }

    /* ========== ПРОВЕРКА СОБЫТИЙ ========== */
    /**
     * @notice Создание токена эмитит событие TokenCreated
     * @dev Проверяет эмит события с правильными параметрами.
     *      Адрес клона не проверяется (генерируется динамически через Clones).
     */
    function test_CreateToken_EmitsEvent() public {
        vm.prank(admin);

        // Первый indexed-параметр (tokenAddress) не проверяем — false
        // creator (admin) проверяем — true
        vm.expectEmit(false, false, false, true);
        emit IInventoryTokenFactory.TokenCreated(
            address(0), // не проверяем точный адрес клона
            "Steel",
            "STL",
            unicode"Сталь",
            admin
        );

        factory.createToken("Steel", "STL", unicode"Сталь");
    }
}