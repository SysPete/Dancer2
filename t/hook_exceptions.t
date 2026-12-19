use strict;
use warnings;

# What an exception thrown in a hook or a route looks like by the time it
# reaches on_hook_exception, on_route_exception, the log and the response.

use Test::More;
use Plack::Test;
use HTTP::Request::Common;

{
    package My::Exception;
    use overload '""' => sub { 'My::Exception: ' . $_[0]->{message} },
      fallback => 1;
    sub new { my ( $class, %args ) = @_; bless {%args}, $class }
}

{
    # An exception that is false in boolean context, so a plain
    # "if ($@)" does not see it.
    package My::FalseException;
    use overload 'bool' => sub {0}, '""' => sub {'false exception'},
      fallback => 1;
    sub new { bless {}, shift }
}

my %seen;
my %line;

{
    package App::HookExceptions;
    use Dancer2;

    set logger => 'capture';

    hook before => sub {
        response_header 'X-Before' => 'set';
        my $path = request->path;
        $line{string} = __LINE__; die 'boom' if $path eq '/before/string';
        die "boom\n" if $path eq '/before/newline';
        die My::Exception->new( message => 'object boom' )
          if $path eq '/before/object';
        die bless {}, 'My::Plain' if $path eq '/before/plain-object';
        die My::FalseException->new if $path eq '/before/false';
    };

    hook after => sub {
        $line{after} = __LINE__; die 'after boom' if request->path eq '/after';
    };

    hook on_hook_exception => sub {
        my ( $app, $error, $position ) = @_;
        $seen{hook_exception} = $error;
        $seen{position}       = $position;
    };

    hook on_route_exception => sub {
        my ( $app, $error ) = @_;
        $seen{route_exception} = $error;
        $seen{has_request}     = $app->has_request;
        $seen{before_header}   = $app->response->header('X-Before');
    };

    get '/before/:what' => sub { $seen{route_ran} = 1; 'route ran' };
    get '/after'        => sub {'route ran'};

    get '/route/object' => sub {
        die My::Exception->new( message => 'route boom' );
    };

    get '/route/false' => sub { die My::FalseException->new };
}

my $app    = App::HookExceptions->to_app;
my $test   = Plack::Test->create($app);
my $logger = App::HookExceptions->dancer_app->engine('logger');
my $file   = __FILE__;

sub request_ok {
    my ($path) = @_;
    %seen = ();
    $logger->trapper->read;    # empty the trap
    my $res = $test->request( GET $path );
    return ( $res, [ map $_->{message}, @{ $logger->trapper->read } ] );
}

subtest 'a string died in a before hook' => sub {
    my ( $res, $logs ) = request_ok('/before/string');

    is $res->code, 500, 'the request fails with a 500';
    ok !$seen{route_ran}, 'the route does not run';
    is $seen{position}, 'core.app.before_request',
      'on_hook_exception is told which hook failed';

    my $hook_error = qr{
        Hook\ error:\ boom\ at\ \Q$file\E\ line\ $line{string}\.\n
        \ at\ \S*Dancer2/Core/App\.pm\ line\ \d+\.\n
    }x;
    my $filter_error = qr{
        Exception\ caught\ in\ 'core\.app\.before_request'\ filter:\ $hook_error
    }x;

    like $seen{hook_exception}, qr{\A$hook_error\z},
      'on_hook_exception gets the error with a Hook error prefix';
    like $seen{route_exception},
      qr{\A$filter_error\ at\ \S*Dancer2/Core/Role/Hookable\.pm\ line\ \d+\.\n\z}x,
      'on_route_exception gets it wrapped again with the failing filter';

    is scalar @$logs, 2, 'two errors are logged';
    like $logs->[0], qr{\A$filter_error\z}, 'the filter failure is logged';
    like $logs->[1],
      qr{\ARoute\ exception:\ $filter_error\ at\ \S*Hookable\.pm\ line\ \d+\.\n\z}x,
      'then the route exception is logged';
};

subtest 'a string ending in a newline died in a before hook' => sub {
    request_ok('/before/newline');

    like $seen{hook_exception},
      qr{\AHook error: boom\n at \S*Dancer2/Core/App\.pm line \d+\.\n\z},
      'the hook adds no location of its own, but Carp still adds one';
};

subtest 'an object died in a before hook' => sub {
    my ($res) = request_ok('/before/object');

    is $res->code, 500, 'the request fails with a 500';
    is ref $seen{hook_exception}, '',
      'on_hook_exception gets a string, not the object';
    is ref $seen{route_exception}, '',
      'on_route_exception gets a string, not the object';
    like $seen{route_exception},
      qr{\AException caught in 'core\.app\.before_request' filter: Hook error: My::Exception: object boom at },
      'the string holds the stringified object';
};

subtest 'an object with no string overload died in a before hook' => sub {
    request_ok('/before/plain-object');

    like $seen{route_exception}, qr{Hook error: My::Plain=HASH\(0x[0-9a-f]+\) at },
      'the string holds the default stringification of the object';
};

subtest 'a false exception died in a before hook' => sub {
    my ($res) = request_ok('/before/false');

    is $res->code, 200, 'the request succeeds';
    ok $seen{route_ran}, 'the route runs';
    ok !exists $seen{hook_exception}, 'on_hook_exception is not called';
    ok !exists $seen{route_exception}, 'on_route_exception is not called';
};

subtest 'state seen by on_route_exception after a before hook dies' => sub {
    my ($res) = request_ok('/before/string');

    ok !$seen{has_request}, 'the request has already been cleared';
    is $seen{before_header}, undef,
      'the response is a new one, without the header the hook set';
    is $res->header('X-Before'), undef,
      'and the error response does not carry that header';
};

subtest 'a string died in an after hook' => sub {
    my ( $res, $logs ) = request_ok('/after');

    is $res->code, 500, 'the request fails with a 500';
    is $res->content_type, 'text/plain',
      'the plain text response from to_app, not an error page';
    is $seen{position}, 'core.app.after_request',
      'on_hook_exception is told which hook failed';
    ok !exists $seen{route_exception}, 'on_route_exception is not called';

    my $filter_error = qr{
        Exception\ caught\ in\ 'core\.app\.after_request'\ filter:\ Hook\ error:\ after\ boom\ at\ \Q$file\E\ line\ $line{after}\.\n
        \ at\ \S*Dancer2/Core/App\.pm\ line\ \d+\.\n
    }x;

    like $res->content,
      qr{\AInternal\ Server\ Error\n\n$filter_error\ at\ \S*Hookable\.pm\ line\ \d+\.\n\z}x,
      'the body holds the wrapped error';
    is scalar @$logs, 1, 'one error is logged';
    like $logs->[0], qr{\A$filter_error\z}, 'the filter failure is logged';
};

subtest 'an object died in a route' => sub {
    my ( $res, $logs ) = request_ok('/route/object');

    is $res->code, 500, 'the request fails with a 500';
    isa_ok $seen{route_exception}, 'My::Exception',
      'on_route_exception gets the object itself';
    is_deeply $logs, ['Route exception: My::Exception: route boom'],
      'the stringified object is logged';
};

subtest 'a false exception died in a route' => sub {
    my ( $res, $logs ) = request_ok('/route/false');

    is $res->code, 500, 'the request fails with a 500';
    is $seen{route_exception}, 'Zombie Error',
      'on_route_exception gets "Zombie Error" in place of the false exception';
    is_deeply $logs, ['Route exception: Zombie Error'], 'and that is logged';
};

{
    package App::RouteExceptionHalts;
    use Dancer2;

    set logger => 'capture';

    hook before => sub { die 'before boom' if request->path eq '/before' };

    hook on_route_exception => sub {
        my ( $app, $error ) = @_;
        $app->response->status(418);
        $app->response->header( 'X-Error' => 'handled' );
        $app->halt("handled: $error");
    };

    get '/route'  => sub { die 'route boom' };
    get '/before' => sub {'route ran'};
}

subtest 'on_route_exception can supply the response by halting' => sub {
    my $test   = Plack::Test->create( App::RouteExceptionHalts->to_app );
    my $logger = App::RouteExceptionHalts->dancer_app->engine('logger');

    for my $path (qw</route /before>) {
        $logger->trapper->read;
        my $res = $test->request( GET $path );
        is $res->code, 418, "$path: the status the hook set is sent";
        is $res->header('X-Error'), 'handled',
          "$path: so is the header the hook set";
        like $res->content, qr{\Ahandled: .*boom},
          "$path: so is the content it halted with";
        ok !grep( $_->{message} =~ /^Route exception/,
            @{ $logger->trapper->read } ),
          "$path: the route exception is not logged";
    }
};

my %hook_seen;

{
    package App::HookExceptionHalts;
    use Dancer2;

    set logger => 'capture';

    hook before => sub {
        response_header 'X-Before' => 'set';
        die 'before boom' if request->path eq '/before';
    };

    hook after => sub { die 'after boom' if request->path eq '/after' };

    hook on_hook_exception => sub {
        my ( $app, $error, $position ) = @_;
        $hook_seen{has_request} = $app->has_request;
        $app->response->status(418);
        $app->halt("handled in $position");
    };

    get '/before' => sub { $hook_seen{route_ran} = 1; 'route ran' };
    get '/after'  => sub {'route ran'};
}

subtest 'on_hook_exception can supply the response by halting' => sub {
    my $test = Plack::Test->create( App::HookExceptionHalts->to_app );

    for my $case (
        [ '/before', 'core.app.before_request' ],
        [ '/after',  'core.app.after_request' ],
      )
    {
        my ( $path, $position ) = @$case;
        %hook_seen = ();
        my $res = $test->request( GET $path );
        ok $hook_seen{has_request}, "$path: the hook still has the request";
        is $res->code, 418, "$path: the status the hook set is sent";
        is $res->content, "handled in $position",
          "$path: so is the content it halted with";
        is $res->header('X-Before'), 'set',
          "$path: the response keeps headers set before the error";
        ok !$hook_seen{route_ran}, "$path: the route does not run"
          if $path eq '/before';
    }
};

{
    package App::RawHooks;
    use Dancer2;
    set logger => 'capture';
    get '/' => sub {'route ran'};
}

subtest 'hooks that bypass Dancer2::Core::Hook' => sub {
    my $dancer_app = App::RawHooks->dancer_app;
    my $test       = Plack::Test->create( App::RawHooks->to_app );
    my $error;

    $dancer_app->replace_hook( 'core.app.route_exception',
        [ sub { $error = $_[1] } ] );

    note 'a compiled hook that dies with a false exception';
    $dancer_app->replace_hook( 'core.app.before_request',
        [ sub { die My::FalseException->new } ] );
    $dancer_app->compile_hooks;
    my $res = $test->request( GET '/' );
    is $res->code, 500, 'the request fails with a 500';
    like $error,
      qr{\AException caught in 'core\.app\.before_request' filter: Zombie Error at },
      'the wrapper reports "Zombie Error" in place of the false exception';

    note 'an uncompiled hook that dies with a false exception';
    undef $error;
    $dancer_app->replace_hook( 'core.app.before_request',
        [ sub { die My::FalseException->new } ] );
    $res = $test->request( GET '/' );
    is $res->code, 500, 'the request fails with a 500';
    is $error, 'Zombie Error',
      'the dispatcher reports "Zombie Error" in place of the false exception';

    # execute_hook always sets a response, so only a direct call to the
    # compiled hook reaches it without one.
    note 'a compiled hook called with no response';
    my $ran;
    $dancer_app->replace_hook( 'core.app.before_request',
        [ sub { $ran++ } ] );
    $dancer_app->compile_hooks;
    local $Dancer2::Core::Route::RESPONSE;
    $dancer_app->hooks->{'core.app.before_request'}[0]->();
    is $ran, 1, 'runs when there is no response to have been halted';
};

done_testing;
