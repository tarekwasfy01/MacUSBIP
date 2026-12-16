from setuptools import setup

setup(
    name="macusbip",
    version="0.1.58",
    description="Verify and install the signed MacUSBIP macOS package",
    long_description=open("README.md", encoding="utf-8").read(),
    long_description_content_type="text/markdown",
    packages=["macusbip"],
    package_data={"macusbip": ["data/*.zip"]},
    include_package_data=True,
    license_files=["LICENSE"],
    python_requires=">=3.9",
    license="BSD-2-Clause",
    url="https://github.com/tarekwasfy01/MacUSBIP",
    classifiers=[
        "Operating System :: MacOS",
        "Programming Language :: Python :: 3",
        "Programming Language :: Python :: 3 :: Only",
    ],
    entry_points={"console_scripts": ["macusbip=macusbip:main"]},
)
