# Contributing

Thanks for your interest in contributing to `fsm`!

## License of contributions

This project is licensed under the **Apache License, Version 2.0** (see
[LICENSE](LICENSE) and [NOTICE](NOTICE)).

**Every contribution you submit must be provided under the Apache-2.0
license**, including code, documentation, tests, fixtures and any other
material. By submitting a contribution to this project you represent that:

- the contribution is your creation, or you have the right to submit it
  under the Apache-2.0 license;
- if your employer has intellectual-property policies that apply, you have
  the necessary permission to submit;
- you license your contribution under the same Apache-2.0 terms as the
  rest of the project.

We do not accept contributions under other licenses (including
"copyleft-only" or proprietary terms), and we do not run a CLA bot —
the act of submitting a pull request is your agreement to the terms above.

## Trademarks

"ihelpee" and the ihelpee logo are registered trademarks of
**Ihelpee Tecnologia Ltda.** (São Paulo, Brazil — [ihelpee.com](https://ihelpee.com)).

You may not use these trademarks in your own products, forks, or
distributions, except as described in section 6 of the Apache-2.0 license
(attributing origin). In particular:

- do not name forks, packages or derivatives "ihelpee" or anything likely
  to cause confusion with the ihelpee brand;
- the logo and company name in documentation may not be reused in a way
  that implies endorsement.

## Author

The project is authored and maintained by
**[Alex Gotardi](https://github.com/alexgotardi)** — AI & Distributed
Systems Architect at [ihelpee](https://ihelpee.com), Brazil.

- GitHub: [@alexgotardi](https://github.com/alexgotardi)
- LinkedIn: [linkedin.com/in/alexgotardi](https://www.linkedin.com/in/alexgotardi)

## How to contribute

1. Read the [contract](contracts/README.md) and the [test parity
   rules](contracts/SUITE.md) first — behaviour changes must keep every
   language implementation in sync;
2. Keep each language inside its own folder (`ts/`, `go/, `rust/`,
   `python/`, `ruby/`, `php/`, `kotlin/`, `swift/`, `rattle/`, `blood/`);
   the repository root is reserved for cross-cutting files;
3. Run the tests for the languages you touched through Docker (no local
   toolchain needed):
   `docker compose -f <lang>/docker-compose.yml up --build --abort-on-container-exit`
   from the repository root;
4. Open a pull request describing what changed and why.