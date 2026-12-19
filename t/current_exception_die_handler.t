use strict;
use warnings;

# A $SIG{__DIE__} handler that rewrites the location of string errors, as
# Carp::Always and Devel::Confess do, must not stop current_exception
# returning what a hook threw.

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use Scalar::Util qw(refaddr);

{
    package My::Exception;
    sub new { bless {}, shift }
}

my ( %seen, $thrown );

{
    package App::DieHandler;
    use Dancer2;

    set logger   => 'null';
    set template => 'Tiny';

    hook before => sub {
        die $thrown = My::Exception->new if request->path eq '/before';
    };
    hook before_template_render => sub {
        die $thrown = My::Exception->new;
    };
    hook on_hook_exception => sub {
        $seen{hook} = $_[0]->current_exception;
    };
    hook on_route_exception => sub {
        $seen{route} = $_[0]->current_exception;
    };

    get '/before'   => sub {'route ran'};
    get '/template' => sub { template \'unused' };
}

my $test = Plack::Test->create( App::DieHandler->to_app );

# Replaces the trailing location of a string error with another location
# and a stack trace, and leaves references alone.
sub rewriting_handler {
    my ($error) = @_;
    die $error if ref $error;
    $error =~ s/ at \S+ line \d+\.?\n\z//;
    die "$error at elsewhere.pl line 1.\n\tmain::caller() called\n";
}

sub check_recovered {
    for my $path ( '/before', '/template' ) {
        %seen = ();
        undef $thrown;
        is $test->request( GET $path )->code, 500, "$path fails";
        ok $thrown, "$path threw";
        my @handlers =
          $path eq '/before' ? qw(hook route) : qw(route);
        for my $handler (@handlers) {
            ok ref $seen{$handler}
              && refaddr $seen{$handler} == refaddr $thrown,
              "$path: on_${handler}_exception gets the thrown object";
        }
    }
}

subtest 'a handler that rewrites error locations' => sub {
    local $SIG{__DIE__} = \&rewriting_handler;
    check_recovered();
};

for my $module (qw(Carp::Always Devel::Confess)) {
    subtest $module => sub {
        plan skip_all => "$module is not installed"
          unless eval "require $module; 1";
        local $SIG{__DIE__};
        local $SIG{__WARN__};
        $module->import;
        check_recovered();
        $module->unimport;
    };
}

done_testing;
