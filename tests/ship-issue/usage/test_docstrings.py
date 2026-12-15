"""Check that collect.py documents every function in NumPy format.

A function that takes arguments needs a ``Parameters`` section; one that hands
back a value needs ``Returns``, and a generator needs ``Yields``. The check
reads the source with ``ast`` and runs none of it.
"""

from __future__ import annotations

import ast
import re
import unittest
from typing import Iterator, List, Tuple, Union

import support

SCRIPTS = ("collect.py",)
FunctionNode = Union[ast.FunctionDef, ast.AsyncFunctionDef]


def functions(tree: ast.AST, prefix: str = "") -> Iterator[Tuple[str, FunctionNode]]:
    """Yield every function and method of a module with its dotted name.

    Parameters
    ----------
    tree : ast.AST
        A module, class or function node.
    prefix : str
        Dotted name of the node the walk is inside.

    Yields
    ------
    tuple of (str, ast.FunctionDef or ast.AsyncFunctionDef)
        The dotted name and the node.
    """
    for node in ast.iter_child_nodes(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            yield prefix + node.name, node
            yield from functions(node, prefix + node.name + ".")
        elif isinstance(node, ast.ClassDef):
            yield from functions(node, prefix + node.name + ".")


def own_nodes(function: FunctionNode) -> Iterator[ast.AST]:
    """Yield the nodes of a function's body, leaving out nested functions and classes.

    Parameters
    ----------
    function : ast.FunctionDef or ast.AsyncFunctionDef
        The function to walk.

    Yields
    ------
    ast.AST
        Every node that belongs to the function itself.
    """
    pending: List[ast.AST] = list(function.body)
    while pending:
        node = pending.pop()
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Lambda)):
            continue
        yield node
        pending.extend(ast.iter_child_nodes(node))


def has_section(docstring: str, title: str) -> bool:
    """Tell whether a docstring has a NumPy section of the given title.

    Parameters
    ----------
    docstring : str
        The docstring.
    title : str
        The section title, such as ``Parameters``.

    Returns
    -------
    bool
        True when a line holding only the title is followed by a line of
        dashes of the same length.
    """
    return re.search(r"^\s*%s\n\s*-{%d}$" % (re.escape(title), len(title)), docstring, re.MULTILINE) is not None


def missing_sections(name: str, function: FunctionNode) -> List[str]:
    """List what a function's docstring lacks.

    Parameters
    ----------
    name : str
        The function's dotted name, for the message.
    function : ast.FunctionDef or ast.AsyncFunctionDef
        The function.

    Returns
    -------
    list of str
        One message per missing docstring or section; empty when complete.
    """
    docstring = ast.get_docstring(function)
    if not docstring:
        return ["%s: no docstring" % name]
    arguments = function.args
    named = [arg.arg for arg in arguments.posonlyargs + arguments.args + arguments.kwonlyargs]
    named = [arg for arg in named if arg not in ("self", "cls")]
    takes = bool(named or arguments.vararg or arguments.kwarg)
    nodes = list(own_nodes(function))
    yields = any(isinstance(node, (ast.Yield, ast.YieldFrom)) for node in nodes)
    returns = any(
        isinstance(node, ast.Return)
        and node.value is not None
        and not (isinstance(node.value, ast.Constant) and node.value.value is None)
        for node in nodes
    )
    missing: List[str] = []
    if takes and not has_section(docstring, "Parameters"):
        missing.append("%s: no Parameters section" % name)
    if yields and not has_section(docstring, "Yields"):
        missing.append("%s: no Yields section" % name)
    if returns and not yields and not has_section(docstring, "Returns"):
        missing.append("%s: no Returns section" % name)
    return missing


class TestDocstrings(unittest.TestCase):
    """Both scripts document what each function takes and gives back."""

    def test_every_function_has_its_sections(self) -> None:
        missing: List[str] = []
        seen = 0
        for script in SCRIPTS:
            tree = ast.parse((support.SCRIPTS / script).read_text(encoding="utf-8"))
            for name, function in functions(tree):
                seen += 1
                missing += missing_sections("%s %s" % (script, name), function)
        self.assertGreater(seen, 30)
        self.assertEqual(missing, [])

    def test_the_check_itself_sees_a_gap(self) -> None:
        source = (
            "def bare(x):\n    return x\n\n"
            "def told(x):\n    '''Do it.'''\n    return x\n\n"
            "def quiet():\n    '''Do nothing.'''\n\n"
            "def stream(x):\n    '''Give.\n\n    Parameters\n    ----------\n    x : int\n        It.\n    '''\n"
            "    yield x\n"
        )
        found: List[str] = []
        for name, function in functions(ast.parse(source)):
            found += missing_sections(name, function)
        self.assertEqual(
            found,
            ["bare: no docstring", "told: no Parameters section", "told: no Returns section",
             "stream: no Yields section"],
        )


if __name__ == "__main__":
    unittest.main()
