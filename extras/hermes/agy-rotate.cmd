@echo off
rem Hermes runs this as agy (ANTIGRAVITY_COMMAND). Details in agy_rotate.py.
if not defined AGY_ROTATE_PYTHON set "AGY_ROTATE_PYTHON=python"
"%AGY_ROTATE_PYTHON%" -I "%~dp0agy_rotate.py" %*
exit /b %ERRORLEVEL%
