package com.example.bookstore.controller;

import com.example.bookstore.assembler.BookModelAssembler;
import com.example.bookstore.model.Book;
import com.example.bookstore.repository.BookRepository;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import org.springframework.hateoas.EntityModel;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;

/**
 * REST controller for books, instrumented with Micrometer.
 */
@RestController
@RequestMapping("/books")
public class BookController {

    private final BookRepository repo;
    private final BookModelAssembler assembler;

    // Application-specific metrics, exposed at /actuator/prometheus
    private final Counter booksCreated;
    private final Counter lookupsFound;
    private final Counter lookupsNotFound;
    private final Timer listTimer;

    public BookController(BookRepository repo, BookModelAssembler assembler, MeterRegistry registry) {
        this.repo = repo;
        this.assembler = assembler;

        this.booksCreated = Counter.builder("bookstore.books.created")
                .description("Books created through the API")
                .register(registry);
        this.lookupsFound = Counter.builder("bookstore.books.lookups")
                .description("Book lookups by id, by result")
                .tag("result", "found")
                .register(registry);
        this.lookupsNotFound = Counter.builder("bookstore.books.lookups")
                .description("Book lookups by id, by result")
                .tag("result", "not_found")
                .register(registry);
        this.listTimer = Timer.builder("bookstore.books.list")
                .description("Time to read the full book list from the database")
                .register(registry);
        Gauge.builder("bookstore.catalog.size", repo, r -> r.count())
                .description("Books currently stored in the catalog")
                .register(registry);
    }

    @GetMapping
    public List<Book> all() {
        return listTimer.record(() -> repo.findAll());
    }

    @GetMapping("/{id}")
    public EntityModel<Book> one(@PathVariable Long id) {
        Book book = repo.findById(id).orElse(null);
        if (book == null) {
            lookupsNotFound.increment();
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Book " + id + " not found");
        }
        lookupsFound.increment();
        return assembler.toModel(book);
    }

    @PostMapping
    public Book create(@RequestBody Book b) {
        Book saved = repo.save(b);
        booksCreated.increment();
        return saved;
    }
}
